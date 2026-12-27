import unittest
from app.strategy import score_stock, market_sentiment, build_limit_ladder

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

if __name__=="__main__": unittest.main()
