"""Run a scenario with datetime.date.today() set to the business time zone (Asia/Dhaka).
The scenarios build their date ranges from the Python date, while the database works in the business time zone. Between
18:00 and 24:00 UTC the two dates differ, which makes date-range checks fail by one day. Usage: python3 run_dhaka.py scenario_x.py"""
import datetime, runpy, sys
from zoneinfo import ZoneInfo


class _Date(datetime.date):
    @classmethod
    def today(cls):
        return datetime.datetime.now(ZoneInfo('Asia/Dhaka')).date()


datetime.date = _Date
runpy.run_path(sys.argv[1], run_name='__main__')
