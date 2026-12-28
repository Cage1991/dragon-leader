import 'dart:convert';
import 'package:dragon_leader/direct_market.dart';
import 'package:dragon_leader/main.dart';
import 'package:dragon_leader/market_data.dart' hide number;
import 'package:flutter/material.dart' hide DataRow;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main(){
  testWidgets('small phone renders rank and linked daily volume; switches intraday', (tester) async {
    tester.view.physicalSize=const Size(360,780);
    tester.view.devicePixelRatio=1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final previous=DirectMarket.instance;
    DirectMarket.instance=DirectMarket(client:MockClient((r) async=>http.Response(jsonEncode({'data':{'klines':[
      '2026-01-05,10,11,12,9,1200', '2026-01-06,11,10,12,9,800'
    ]}}),200)));
    addTearDown(()=>DirectMarket.instance=previous);
    Popularity.instance.items={'600000':{'rank':27,'change':3}};
    Popularity.instance.fetchedAt=DateTime.now();
    await tester.pumpWidget(MaterialApp(theme:ThemeData.dark(),home:const StockChartPage(baseUrl:'',apiKey:'',stocks:[{'code':'600000','name':'浦发银行','latest_price':10.0,'change_pct':1.5}],index:0)));
    await tester.pumpAndSettle();
    expect(find.textContaining('#27'),findsOneWidget);
    expect(find.textContaining('成交量：手'),findsOneWidget);
    expect(find.byWidgetPredicate((w)=>w is CustomPaint&&w.painter is VolumePainter),findsOneWidget);
    expect(tester.takeException(),isNull);
    await tester.tap(find.widgetWithText(ChoiceChip,'分时'));
    await tester.pumpAndSettle();
    expect(find.byWidgetPredicate((w)=>w is CustomPaint&&w.painter is OhlcPainter&&!(w.painter as OhlcPainter).daily),findsOneWidget);
    expect(tester.takeException(),isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
