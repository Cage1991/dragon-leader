import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

double? number(dynamic x) {
  final n = double.tryParse('$x');
  return n != null && n.isFinite ? n : null;
}

/// One shared hourly leaderboard request, never one request per stock.
class Popularity extends ChangeNotifier {
  static final instance = Popularity();
  final http.Client client;
  Popularity({http.Client? client}) : client=client??http.Client();
  Map<String, Map<String, dynamic>> items = {};
  DateTime? fetchedAt;
  bool busy = false, stale = false;
  String error = '';
  Future<void> refresh() async {
    if (busy || (fetchedAt != null && DateTime.now().difference(fetchedAt!).inSeconds < 60)) return;
    busy = true;
    try {
      final response = await client.get(Uri.https('dq.10jqka.com.cn', '/fuyao/hot_list_data/out/hot_list/v1/stock',
        {'stock_type':'a','type':'hour','list_type':'normal'}), headers: {
          'User-Agent':'Mozilla/5.0', 'Referer':'https://eq.10jqka.com.cn/'
        }).timeout(const Duration(seconds:12));
      if (response.statusCode != 200) throw Exception('HTTP ${response.statusCode}');
      final data = jsonDecode(utf8.decode(response.bodyBytes)) as Map<String,dynamic>;
      final list = data['data']?['stock_list'];
      if (data['status_code'] != 0 || list is! List || list.isEmpty) throw const FormatException('榜单为空');
      final next = <String,Map<String,dynamic>>{};
      for (final r in list.whereType<Map>()) {
        final rank = number(r['order']);
        final code = '${r['code']}';
        if (RegExp(r'^\d{6}$').hasMatch(code) && rank != null && rank > 0 && rank == rank.roundToDouble()) {
          next[code] = {'rank':rank.toInt(),'change':number(r['hot_rank_chg'])};
        }
      }
      if (next.isEmpty) throw const FormatException('排名字段缺失');
      items = next; fetchedAt = DateTime.now(); stale = false; error = '';
    } catch (_) {
      stale = true; error = '小时榜暂不可用';
    } finally { busy = false; notifyListeners(); }
  }
  String label(String code) {
    final r = items[code];
    if (r != null) {
      final change=r['change'] as num?;
      final movement=change==null?'':change==0?' · 持平':change>0?' · ↑${change.toInt()}':' · ↓${change.abs().toInt()}';
      return '${stale ? '旧榜 ' : ''}同花顺 1h #${r['rank']}$movement';
    }
    if (stale || fetchedAt == null) return '同花顺 1h 暂无数据';
    return '同花顺 1h 未在返回榜单内';
  }
  String get timestamp {
    final t = fetchedAt;
    return t == null ? '等待小时榜' : '榜单获取 ${t.month}/${t.day} ${t.hour.toString().padLeft(2,'0')}:${t.minute.toString().padLeft(2,'0')}';
  }
}

