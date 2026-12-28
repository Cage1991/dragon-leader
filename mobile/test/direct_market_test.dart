import 'package:dragon_leader/gbk.dart';
import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:dragon_leader/main.dart' as app;
import 'package:flutter_test/flutter_test.dart';
import 'package:dragon_leader/direct_market.dart';
void main(){
  test('application entry point compiles',(){expect(const app.DragonApp(),isNotNull);});
  test('mainboard excludes ChiNext, STAR and ST',(){
    expect(isMain('600000','浦发银行'),isTrue);
    expect(isMain('000001','平安银行'),isTrue);
    expect(isMain('300001'),isFalse);
    expect(isMain('688001'),isFalse);
    expect(isMain('000001','*ST'),isFalse);
  });
  test('quote and bars reject invalid or inconsistent prices and retain actual dates',(){
    final q=DirectMarket.quote({'f12':'600000','f14':'浦发银行','f2':11,'f18':10,'f3':10,'f124':1760000000});
    expect(q?['code'],'600000');expect(q?['change_pct'],10);
    expect(DirectMarket.quote({'f12':'600000','f14':'X','f2':11,'f18':10,'f3':1}),isNull);
    final x=DirectMarket.bar('2026-01-05',10,11,11,9,100);
    expect(x?['volume'],100);expect(DirectMarket.bar('2026-01-05',10,11,9,8,20),isNull);
  });
  test('unknown nine-factor criteria never pass and strict does not invent results',(){
    final s=DirectMarket.evaluate({'code':'600000','change_pct':9},[],fresh:false,now:DateTime.utc(2026,1,5,9,45));
    expect(s['strict'],false);expect(s['leader_score'],0);
    expect((s['rules'] as Map)['赚钱效应'],'待核验');
  });
  test('daily and minute indicators preserve volume and order',(){
    final b=DirectMarket.bar('202601051000',10,10,11,9,20)!;
    final a=DirectMarket.bar('202601050959',10,10,11,9,10)!;
    expect(DirectMarket.result([b,a],'test','1')['items'],[a,b]);
    expect(DirectMarket.ma([a,b],2),10);
  });
  test('provider page cap does not truncate list at short first page',()async{
    final answers=[{'f12':'600000'},{'f12':'600001'},{'f12':'600002'}];
    final client=MockClient((req)async{
      final p=int.parse(req.url.queryParameters['pn']!);
      return http.Response(jsonEncode({'data':{'total':3,'diff':[answers[p-1]]}}),200);
    });
    final m=DirectMarket(client:client);
    final a=await m.listing('m:1+t:2',(r)=>{'code':r['f12']},maxPages:3);
    expect(a.length,3);expect(m.listingQuality['m:1+t:2']?['complete'],true);
  });
  test('transient gateway error retries; rate limit does not',()async{
    var calls=0;
    final c=MockClient((req)async{
      calls++;
      if(calls==1)return http.Response('',502);
      return http.Response(jsonEncode({'data':{'total':1,'diff':[{'f12':'600000'}]}}),200);
    });
    final m=DirectMarket(client:c);
    final a=await m.listing('m:1+t:2',(r)=>{'code':r['f12']},maxPages:1);
    expect(calls,2);expect(a.length,1);
    var rateCalls=0;
    final limited=DirectMarket(client:MockClient((req)async{rateCalls++;return http.Response('',429);}));
    await expectLater(limited.page('m:1+t:2',1),throwsStateError);
    expect(rateCalls,1);
  });
  test('GBK decoder preserves domestic names and Tencent timestamps are dated',(){
    expect(decodeGbk([0xc6,0xd6,0xb7,0xa2,0xd2,0xf8,0xd0,0xd0]),'浦发银行');
    final f=List<String>.filled(50,'');f[1]='浦发银行';f[2]='600000';f[3]='11.10';f[4]='10.9';f[5]='11';f[6]='123';f[30]='20261228161459';f[32]='1.83';f[33]='11.2';f[34]='10.8';f[35]='11.1/123/135000';
    final a=DirectMarket.parseTencentQuotes('v_sh600000="'+f.join('~')+'";');
    expect(a.single['quote_time'],'2026-12-28 16:14:59');expect(a.single['name'],'浦发银行');expect(a.single['volume'],123);
    expect(DirectMarket.sinaQuote({'code':'600000','name':'浦发银行','trade':'11.10','settlement':'10.90','volume':100})?['quote_time'],null);
  });
}
