"""Offline fixtures model provider formats; never insert these into production."""
import json
import tempfile
import unittest
from datetime import datetime
from pathlib import Path
from unittest.mock import patch
from types import SimpleNamespace

from app import multi_market as m


def quote_line(code="600519", name="测例", price="11", prev="10", pct="10", timestamp="20261228103000"):
    fields = [""] * 52
    values = {1:name, 2:code, 3:price, 4:prev, 30:timestamp, 32:pct, 35:"11/10/123456",
              37:"12.3456", 38:"1.5", 43:"10", 47:"11", 49:"1.2"}
    for k,v in values.items():
        fields[k] = v
    sym = ("sh" if code.startswith("6") else "sz") + code
    return 'v_' + sym + '="' + "~".join(fields) + '";'


class MarketTests(unittest.TestCase):
    def test_tencent_filters_and_correct_amount(self):
        data = quote_line() + quote_line("300001") + quote_line("688001") + quote_line("600002", "*ST样例")
        rows = m.parse_tencent(data)
        self.assertEqual([r["code"] for r in rows], ["600519"])
        self.assertEqual(rows[0]["turnover_yuan"], 123456)
        self.assertEqual(rows[0]["source"], "Tencent")
        self.assertTrue(m.at_limit(rows[0]))
        self.assertEqual(m.parse_tencent(quote_line(timestamp="invalid")), [])
        self.assertEqual(m.parse_tencent(quote_line(pct="9")), [])

    def test_sina_does_not_invent_timestamp_limit_or_volume_ratio(self):
        row = m.sina_quote({"code":"000858","name":"测例","trade":"11","settlement":"10","amount":123,"ticktime":"15:00:00"})
        self.assertEqual(row["turnover_yuan"],123)
        self.assertFalse(row["quote_date_verified"])
        self.assertIsNone(row["limit_up_price"])
        self.assertIsNone(row["volume_ratio"])
        self.assertFalse(m.at_limit(row))
        self.assertIsNone(m.sina_quote({"code":"830001","name":"北交所","trade":"11","settlement":"10"}))

    def test_directories_and_board_main_scope(self):
        data = 'var S = ' + json.dumps({"gn_test":"gn_test,测试概念,3,10,0.1,2,0,0,sh600001,0,0,0,测试"}) + ";"
        boards = m.parse_directory(data,"concept")
        self.assertEqual(boards[0]["code"], "gn_test")
        q = m.parse_tencent(quote_line())[0]
        board = m.board_result(boards[0],[{"code":"600519","name":"测例"}],0,{"600519":q})
        self.assertEqual(board["change_pct"], 10)
        self.assertEqual(board["member_count"],1)
        self.assertEqual(board["limit_up_count"],1)
        incomplete = m.board_result(boards[0],[{"code":"600519"},{"code":"000858"}],0,{"600519":q})
        self.assertIsNone(incomplete["change_pct"])
        self.assertIsNone(incomplete["leading_stock"])
        empty = m.board_result(boards[0],None,None,{})
        self.assertIsNone(empty["change_pct"])

    def test_cache_and_provider_failover(self):
        with tempfile.TemporaryDirectory() as td, patch.object(m,"settings",SimpleNamespace(db_path=str(Path(td)/"test.db"))):
            m.cache_write("universe",["600519"])
            row = m.parse_tencent(quote_line())[0]
            with patch.object(m,"_tencent_market",side_effect=m.ProviderUnavailable("HTTP 429")), patch.object(m,"_sina_market",return_value=([row],1)):
                snapshot = m.quotes()
                self.assertEqual(snapshot["source"],"Sina")
                self.assertTrue(snapshot["errors"])
            m.cache_write("quotes",snapshot)
            with patch.object(m,"in_session",return_value=True):
                cached = m.quotes()
                self.assertTrue(cached["reused"])
            cached,_ = m.cache_read("quotes")
            self.assertEqual(cached["source"],"Sina")

    def test_provider_failure_without_cache_is_unavailable(self):
        with tempfile.TemporaryDirectory() as td, patch.object(m,"settings",SimpleNamespace(db_path=str(Path(td)/"test.db"))), patch.object(m,"_sina_market",side_effect=m.ProviderUnavailable("HTTP 429")):
            snap=m.quotes()
            self.assertEqual(snap["rows"],[])
            self.assertTrue(snap["stale"])
            self.assertIsNone(snap["source"])

    def test_partial_dashboard_does_not_claim_ladder(self):
        q=m.parse_tencent(quote_line())[0]
        board={"kind":"industry","name":"测试","code":"test"}
        result=m.board_result(board,[{"code":"600519"}],0,{"600519":q})
        with patch.object(m,"_now",return_value=datetime(2026,12,28,10,30,tzinfo=m.TZ)), patch.object(m,"quotes",return_value={"rows":[q],"expected":1,"source":"Tencent","stale":False,"errors":[]}), patch.object(m,"refresh_boards",return_value=({"industry":[result],"concept":[]},[])):
            data=m.build_payload()
            self.assertEqual(data["stock_count"],1)
            self.assertEqual(data["limit_up_count"],1)
            self.assertEqual(data["limit_up_ladder"]["counts"],{})
            self.assertIsNone(data["limit_up_pool"][0]["consecutive_limit_ups"])
            self.assertEqual(data["data_quality"]["computed_boards"],1)

    def test_pagination_rejects_incomplete_and_duplicate(self):
        item={"symbol":"sh600519","code":"600519","name":"测试"}
        with patch.object(m.sina_http,"get",side_effect=["101",json.dumps([item]*100),json.dumps([item])]), patch.object(m.sina_http,"fail"):
            with self.assertRaises(m.ProviderUnavailable):
                m._sina_node("hs_a")

    def test_http_cooldown_prevents_retry(self):
        http=m.PublicHTTP(0)
        http.fail(2700)
        with patch.object(m,"urlopen") as mock:
            with self.assertRaises(m.ProviderUnavailable):
                http.get("https://example.com")
            mock.assert_not_called()


if __name__ == "__main__":
    unittest.main()
