import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:dragon_leader/market_data.dart';

void main() {
  test('uses provider rank, hourly scope and one shared request', () async {
    var calls=0;
    final p=Popularity(client:MockClient((r) async {
      calls++;
      expect(r.url.queryParameters['type'],'hour');
      return http.Response(jsonEncode({'status_code':0,'data':{'stock_list':[
        {'code':'600000','order':27,'hot_rank_chg':3},
        {'code':'000001','order':null}
      ]}}),200);
    }));
    await p.refresh(); await p.refresh();
    expect(calls,1);
    expect(p.label('600000'),contains('#27'));
    expect(p.label('000001'),contains('未在返回榜单内'));
    expect(p.items['600000']?['change'],3);
  });
  test('failed provider never reports an invented rank', () async {
    final p=Popularity(client:MockClient((_) async=>http.Response('denied',403)));
    await p.refresh();
    expect(p.stale,true); expect(p.fetchedAt,null);
    expect(p.label('600000'),contains('暂无数据'));
  });
  test('numeric parsing rejects non finite values', () {
    expect(number('NaN'),null);expect(number('Infinity'),null);expect(number('12.5'),12.5);
  });
}
