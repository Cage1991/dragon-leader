import unittest
from app.strategy import score_stock, market_sentiment, build_limit_ladder
from app.market import get_intraday_bars, get_daily_bars, _normalize_bars
import pandas as pd

class StrategySmokeTests(unittest.TestCase):
    def test_score_is_bounded_and_observation_only(self):
        result=score_stock({"code":"600000","name":"测试","change_pct":9.8,"turnover_pct":8,"turnover_yuan":1000000000,"volume_ratio":2,"consecutive_limit_ups":2,"blast_count":0})
        self.assertGreaterEqual(result["leader_score"],0)
        self.assertLessEqual(result["leader_score"],100)
        self.assertIn("观察",result["signal"])

    def test_empty_market_is_data_insufficient(self):
        self.assertEqual(market_sentiment(0,0,0)["phase"],"数据不足")

    def test_ladder_groups_boards(self):
        result=build_limit_ladder([{"code":"1","consecutive_limit_ups":1},{"code":"2","consecutive_limit_ups":2},{"code":"3","consecutive_limit_ups":4}])
        self.assertEqual(result["counts"]["first_board"],1)
        self.assertEqual(result["counts"]["second_board"],1)
        self.assertEqual(result["counts"]["high_board"],1)


class MarketAdapterTests(unittest.TestCase):
    def test_rejects_unsupported_minute_period_without_network(self):
        with self.assertRaises(ValueError):
            get_intraday_bars("600000", "3")

    def test_rejects_unsupported_adjustment_without_network(self):
        with self.assertRaises(ValueError):
            get_daily_bars("600000", "20260101", "20261201", "bad")

    def test_normalizes_ohlcv_fields(self):
        frame = pd.DataFrame([{"时间":"2026-12-28 09:31:00","开盘":"10.0","收盘":"10.5","最高":"10.6","最低":"9.9","成交量":"1000","成交额":"10500","涨跌幅":"5.0","换手率":"1.2"}])
        row = _normalize_bars(frame, "时间")[0]
        self.assertEqual(row["time"], "2026-12-28 09:31:00")
        self.assertEqual(row["open"], 10.0)
        self.assertEqual(row["close"], 10.5)
        self.assertEqual(row["volume"], 1000.0)

if __name__=="__main__": unittest.main()
