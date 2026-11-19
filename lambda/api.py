"""Saint Keita Studio API: quote requests, visitor stats and appointment booking, behind one HTTP API.

  POST /lead    quote form -> leads table + email
  POST /hit     page view beacon -> daily counters (no cookies, no personal data)
  GET  /stats   daily views and top pages for one site
  GET  /slots   open appointment times for a barber on a day
  POST /book    claim a slot (a conditional write, so two people can never get the same one)
"""

import json
import os
import time
import uuid
from datetime import date, datetime, timedelta, timezone

import boto3
from boto3.dynamodb.conditions import Key
from botocore.exceptions import ClientError

try:
    from zoneinfo import ZoneInfo

    TZ = ZoneInfo("America/New_York")
except Exception:  # noqa: BLE001 - fall back to EST if the tz database is missing
    TZ = timezone(timedelta(hours=-5))

_ddb = boto3.resource("dynamodb")
_sns = boto3.client("sns")

LEADS = _ddb.Table(os.environ["LEADS_TABLE"])
STATS = _ddb.Table(os.environ["STATS_TABLE"])
BOOKINGS = _ddb.Table(os.environ["BOOKINGS_TABLE"])
TOPIC = os.environ["TOPIC"]
SITES = set(filter(None, os.environ.get("SITES", "studio,fade-theory").split(",")))

LEAD_FIELDS = {"name": 80, "business": 120, "phone": 30, "type": 40, "plan": 40, "message": 2000}

# The demo shop. A real client's hours and staff would come from their own config.
BARBERS = {"marcus": "Marcus", "andre": "Andre", "jaylen": "Jaylen"}
SERVICES = {"skin-fade": "Skin fade", "classic": "Classic cut", "beard": "Beard sculpt", "full": "Cut + beard", "kids": "Kids cut"}
HOURS = {1: (10, 20), 2: (10, 20), 3: (10, 20), 4: (10, 20), 5: (8, 18), 6: (10, 15)}  # Mon=0 closed
SLOT_MINUTES = 45
BOOKING_WINDOW_DAYS = 14


# ---------------------------------------------------------------- helpers
def reply(code, body):
    return {"statusCode": code, "headers": {"Content-Type": "application/json"}, "body": json.dumps(body)}


def body_of(event):
    try:
        data = json.loads(event.get("body") or "{}")
    except (TypeError, ValueError):
        return None
    return data if isinstance(data, dict) else None


def now_local():
    return datetime.now(TZ)


def day_slots(day):
    """Every bookable start time on a day, as 'HH:MM'. Empty when the shop is closed."""
    hours = HOURS.get(day.weekday())
    if not hours:
        return []
    start, end = hours
    out, minute = [], start * 60
    while minute + SLOT_MINUTES <= end * 60:
        out.append(f"{minute // 60:02d}:{minute % 60:02d}")
        minute += SLOT_MINUTES
    return out


def parse_day(text, today):
    """A date inside the booking window, or None."""
    try:
        day = date.fromisoformat(str(text))
    except ValueError:
        return None
    if day < today or day > today + timedelta(days=BOOKING_WINDOW_DAYS):
        return None
    return day


def open_slots(day, taken, now):
    """Slots on `day` that are neither booked nor already in the past."""
    slots = [s for s in day_slots(day) if s not in taken]
    if day == now.date():
        cutoff = f"{now.hour:02d}:{now.minute:02d}"
        slots = [s for s in slots if s > cutoff]
    return slots


def taken_times(site, barber, day):
    res = BOOKINGS.query(KeyConditionExpression=Key("pk").eq(f"{site}#{barber}#{day.isoformat()}"))
    return {item["sk"] for item in res.get("Items", [])}


# ---------------------------------------------------------------- routes
def lead(event):
    data = body_of(event)
    if data is None:
        return reply(400, {"error": "bad request"})
    if str(data.get("website", "")).strip():  # honeypot: humans never see this field
        return reply(200, {"ok": True})
    item = {k: str(data.get(k, "")).strip()[:n] for k, n in LEAD_FIELDS.items()}
    if not (item["name"] and item["business"] and item["phone"]):
        return reply(400, {"error": "name, business and phone are required"})
    item.update(id=str(uuid.uuid4()), created_at=int(time.time()), status="new")
    LEADS.put_item(Item=item)
    _sns.publish(
        TopicArn=TOPIC,
        Subject=f"New SKS lead: {item['business']}"[:100],
        Message=f"{item['name']} from {item['business']} ({item['type']})\nPhone: {item['phone']}\nPlan: {item['plan']}\n\n{item['message'] or '(no message)'}",
    )
    return reply(200, {"ok": True})


def hit(event):
    data = body_of(event) or {}
    site, path = str(data.get("site", "")), str(data.get("path", "/"))[:200]
    if site not in SITES or not path.startswith("/"):
        return reply(204, {})
    STATS.update_item(
        Key={"pk": site, "sk": f"{now_local().date().isoformat()}#{path}"},
        UpdateExpression="ADD #v :one",
        ExpressionAttributeNames={"#v": "views"},
        ExpressionAttributeValues={":one": 1},
    )
    return reply(204, {})


def stats(event):
    q = event.get("queryStringParameters") or {}
    site = q.get("site", "studio")
    if site not in SITES:
        return reply(404, {"error": "unknown site"})
    try:
        days = max(1, min(90, int(q.get("days", "30"))))
    except ValueError:
        days = 30
    start = (now_local().date() - timedelta(days=days - 1)).isoformat()
    res = STATS.query(KeyConditionExpression=Key("pk").eq(site) & Key("sk").gte(start))
    by_day, by_path = {}, {}
    for item in res.get("Items", []):
        day, _, path = item["sk"].partition("#")
        views = int(item.get("views", 0))
        by_day[day] = by_day.get(day, 0) + views
        by_path[path] = by_path.get(path, 0) + views
    series = []
    for i in range(days):
        d = (date.fromisoformat(start) + timedelta(days=i)).isoformat()
        series.append({"date": d, "views": by_day.get(d, 0)})
    top = sorted(by_path.items(), key=lambda kv: -kv[1])[:8]
    return reply(200, {"site": site, "days": series, "total": sum(by_day.values()), "top": [{"path": p, "views": v} for p, v in top]})


def slots(event):
    q = event.get("queryStringParameters") or {}
    barber = q.get("barber", "")
    now = now_local()
    day = parse_day(q.get("date", ""), now.date())
    if barber not in BARBERS or day is None:
        return reply(400, {"error": "pick a barber and a date in the next two weeks"})
    return reply(200, {"barber": barber, "date": day.isoformat(), "slots": open_slots(day, taken_times("fade-theory", barber, day), now)})


def book(event):
    data = body_of(event)
    if data is None:
        return reply(400, {"error": "bad request"})
    now = now_local()
    barber, service = str(data.get("barber", "")), str(data.get("service", ""))
    day = parse_day(data.get("date", ""), now.date())
    slot = str(data.get("time", ""))
    name, phone = str(data.get("name", "")).strip()[:80], str(data.get("phone", "")).strip()[:30]
    if barber not in BARBERS or service not in SERVICES or day is None or not name or not phone:
        return reply(400, {"error": "missing or invalid details"})
    if slot not in open_slots(day, set(), now):
        return reply(400, {"error": "that time isn't bookable"})
    try:
        BOOKINGS.put_item(
            Item={
                "pk": f"fade-theory#{barber}#{day.isoformat()}", "sk": slot, "id": str(uuid.uuid4()),
                "name": name, "phone": phone, "service": service, "created_at": int(time.time()),
                "expires_at": int(time.time()) + 60 * 60 * 24 * 30,
            },
            ConditionExpression="attribute_not_exists(sk)",
        )
    except ClientError as exc:
        if exc.response["Error"]["Code"] == "ConditionalCheckFailedException":
            return reply(409, {"error": "someone just took that time, pick another"})
        raise
    _sns.publish(
        TopicArn=TOPIC,
        Subject=f"Demo booking: {BARBERS[barber]} {day.isoformat()} {slot}",
        Message=f"Fade Theory demo booking\n{SERVICES[service]} with {BARBERS[barber]}\n{day.strftime('%a %b %d')} at {slot}\n{name} · {phone}",
    )
    return reply(200, {"ok": True, "barber": BARBERS[barber], "service": SERVICES[service], "date": day.isoformat(), "time": slot})


ROUTES = {"POST /lead": lead, "POST /hit": hit, "GET /stats": stats, "GET /slots": slots, "POST /book": book}


def handler(event, _context):
    route = (event or {}).get("routeKey", "")
    fn = ROUTES.get(route)
    return fn(event) if fn else reply(404, {"error": "not found"})
