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
    if (r != null) return '${stale ? '旧榜 ' : ''}同花顺 1h #${r['rank']}';
    if (stale || fetchedAt == null) return '同花顺 1h 暂无数据';
    return '同花顺 1h 未在返回榜单内';
  }
  String get timestamp {
    final t = fetchedAt;
    return t == null ? '等待小时榜' : '榜单获取 ${t.month}/${t.day} ${t.hour.toString().padLeft(2,'0')}:${t.minute.toString().padLeft(2,'0')}';
  }
}

/// Direct Tencent fallback keeps chart access independent of backend upgrades.
Future<Map<String,dynamic>> directChart(String code, String period) async {
  if (!RegExp(r'^(60[0135]|00[0123])\d{3}$').hasMatch(code)) throw const FormatException('股票代码不支持');
  final symbol = '${code.startsWith('6') ? 'sh' : 'sz'}$code';
  final daily = period == 'daily';
  final key = daily ? 'day' : 'm$period';
  final uri = daily
    ? Uri.https('web.ifzq.gtimg.cn','/appstock/app/fqkline/get',{'param':'$symbol,day,,,180,'})
    : Uri.https('ifzq.gtimg.cn','/appstock/app/kline/mkline',{'param':'$symbol,m$period,,320'});
  final response = await http.get(uri).timeout(const Duration(seconds:12));
  if (response.statusCode != 200) throw Exception('HTTP ${response.statusCode}');
  final body = jsonDecode(utf8.decode(response.bodyBytes));
  final raw = body['data']?[symbol]?[key];
  if (body['code'] != 0 || raw is! List) throw const FormatException('行情源无数据');
  var bars = <Map<String,dynamic>>[];
  for (final r in raw.whereType<List>()) {
    if (r.length < 6) continue;
    final o=number(r[1]), c=number(r[2]), h=number(r[3]), l=number(r[4]), v=number(r[5]);
    if (o==null || c==null || h==null || l==null || l<=0 || l>o || l>c || h<o || h<c) continue;
    var time='${r[0]}';
    if (!daily && RegExp(r'^\d{12}$').hasMatch(time)) {
      time='${time.substring(0,4)}-${time.substring(4,6)}-${time.substring(6,8)} ${time.substring(8,10)}:${time.substring(10,12)}';
    }
    bars.add({'time':time,'open':o,'close':c,'high':h,'low':l,'volume':v!=null&&v>=0?v:null});
  }
  bars.sort((a,b)=>'${a['time']}'.compareTo('${b['time']}'));
  if (bars.isEmpty) throw const FormatException('暂无有效行情');
  if (!daily) bars=bars.where((r)=>'${r['time']}'.substring(0,10)=='${bars.last['time']}'.substring(0,10)).toList();
  return {'items':bars,'source':'腾讯财经 · 手机直连','as_of':bars.last['time'], 'volume_unit':'手',
    'warning':'公开行情可能延迟；以图表日期为准。','stale':false};
}
