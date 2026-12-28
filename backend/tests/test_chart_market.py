import json
import unittest
from unittest.mock import patch
from app import chart_market as c

class ChartTests(unittest.TestCase):
    def setUp(self):
        c._cache.clear()

    def test_tencent_minute(self):
        body=json.dumps({"code":0,"data":{"sz002212":{"m1":[["202612281501","8.0","8.1","8.2","8.0","30"],["202612281500","8.1","8.1","8.2","8","12"]]}}})
        with patch.object(c.tx_chart,"get",return_value=body):
            r=c.intraday_chart("002212","1")
            self.assertEqual(r["source"],"腾讯财经")
            self.assertEqual(r["items"][0]["volume"],12)
            self.assertEqual(len(r["items"]),2)

    def test_sina_fallback_and_volume(self):
        body=json.dumps([{"day":"2026-12-28 15:00:00","open":"8","close":"8.1","high":"8.2","low":"8","volume":"2000"}])
        with patch.object(c.tx_chart,"get",side_effect=c.ProviderUnavailable("限流")),patch.object(c.sina_chart,"get",return_value=body):
            r=c.intraday_chart("002212","5")
            self.assertEqual(r["source"],"新浪财经")
            self.assertEqual(r["items"][0]["volume"],20)

    def test_cache_after_failure(self):
        body=json.dumps({"code":0,"data":{"sz002212":{"m1":[["202612281500",8,8,8,8,20]]}}})
        with patch.object(c.tx_chart,"get",return_value=body):
            c.intraday_chart("002212","1")
        key=("min","002212","1")
        t,r=c._cache[key]
        c._cache[key]=(t-120,r)
        with patch.object(c.tx_chart,"get",side_effect=c.ProviderUnavailable("限流")):
            self.assertTrue(c.intraday_chart("002212","1")["stale"])

    def test_daily_and_adjust_strict(self):
        body=json.dumps({"code":0,"data":{"sz002212":{"day":[["2026-12-28",8,8,8,8,5]]}}})
        with patch.object(c.tx_chart,"get",return_value=body),patch.object(c.sina_chart,"get") as sina:
            self.assertEqual(c.daily_chart("002212","20261201","20261228","")["items"][0]["time"],"2026-12-28")
            with self.assertRaises(c.ProviderUnavailable):
                c.daily_chart("002212","20261201","20261228","qfq")
            sina.assert_not_called()

    def test_bad_rows_and_period(self):
        with self.assertRaises(ValueError): c.intraday_chart("002212","2")
        with self.assertRaises(c.ProviderUnavailable):
            c.parse_tencent('{"code":0,"data":{"sz002212":{"m1":[["202612281500",9,8,7,6,5]]}}}',"sz002212","m1")
