import os
import sys
from datetime import date, datetime
from unittest import mock

os.environ.update(LEADS_TABLE="l", STATS_TABLE="s", BOOKINGS_TABLE="b", TOPIC="arn:aws:sns:us-east-2:0:t", AWS_DEFAULT_REGION="us-east-2")
with mock.patch("boto3.resource"), mock.patch("boto3.client"):
    sys.path.insert(0, os.path.dirname(__file__))
    import api


def test_closed_on_monday():
    assert api.day_slots(date(2026, 11, 23)) == []


def test_weekday_slots_fit_inside_hours():
    s = api.day_slots(date(2026, 11, 24))  # Tuesday 10-20
    assert s[0] == "10:00" and s[-1] == "19:00" and "19:45" not in s


def test_sunday_short_day():
    s = api.day_slots(date(2026, 11, 29))  # Sunday 10-15
    assert s[0] == "10:00" and s[-1] == "13:45"


def test_past_times_today_are_hidden():
    now = datetime(2026, 11, 24, 13, 0, tzinfo=api.TZ)
    s = api.open_slots(now.date(), {"14:30"}, now)
    assert "12:15" not in s and "13:00" not in s and "13:45" in s and "14:30" not in s


def test_booking_window():
    today = date(2026, 11, 24)
    assert api.parse_day("2026-11-24", today) == today
    assert api.parse_day("2026-11-23", today) is None
    assert api.parse_day("2026-12-09", today) is None
    assert api.parse_day("nope", today) is None


def test_unknown_route_is_404():
    assert api.handler({"routeKey": "GET /admin"}, None)["statusCode"] == 404


def test_honeypot_lead_is_dropped_silently():
    api.LEADS = mock.Mock()
    r = api.handler({"routeKey": "POST /lead", "body": '{"website":"spam","name":"x","business":"y","phone":"1"}'}, None)
    assert r["statusCode"] == 200 and not api.LEADS.put_item.called


def test_book_rejects_bad_slot():
    api.BOOKINGS = mock.Mock()
    body = '{"barber":"marcus","service":"classic","date":"%s","time":"03:00","name":"A","phone":"1"}' % api.now_local().date().isoformat()
    r = api.handler({"routeKey": "POST /book", "body": body}, None)
    assert r["statusCode"] == 400 and not api.BOOKINGS.put_item.called
