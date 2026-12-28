import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:dragon_leader/direct_market.dart';
import 'package:shared_preferences/shared_preferences.dart';
const live=bool.fromEnvironment('LIVE_MARKET_TEST');
void main(){
  TestWidgetsFlutterBinding.ensureInitialized();
  // Opt-in network smoke test: remove Flutter test binding's fake 400 client.
  HttpOverrides.global=null;
  test('actual dated Shanghai and Shenzhen daily and one-minute bars',()async{
    final m=DirectMarket();
    for(final code in ['600000','000001']){
      for(final period in ['daily','1']){
        final result=await m.chart(code,period);
        final bars=listRows(result['items']);
        expect(bars,isNotEmpty);
        expect(DateTime.tryParse(bars.last['time'].toString()),isNotNull);
        expect(bars.any((r)=>(number(r['volume'])??0)>0),true);
        print('$code $period: '+result['source'].toString()+' '+result['as_of'].toString()+' '+bars.length.toString()+' bars');
      }
    }
  },skip:!live,timeout:const Timeout(Duration(minutes:2)));
  test('public main-board market coverage and dated quotes',()async{
    SharedPreferences.setMockInitialValues({});
    final m=DirectMarket();
    final q=await m.lookup('600000');
    expect(q['code'],'600000');
    final d=await m.dashboard();
    print('market stocks: '+d['stock_count'].toString()+' quality: '+d['data_quality'].toString()+' source: '+d['data_source'].toString());
    expect(number(d['stock_count'])??0,greaterThan(1000));
    final quality=d['data_quality'] as Map;
    expect(number(quality['expected_stocks'])??0,greaterThan(1000));
    expect(quality['universe_complete'],true);
    expect((number(quality['covered_stocks'])??0)/(number(quality['expected_stocks'])??1),greaterThanOrEqualTo(.9));
    expect(listRows(d['stocks']).every((r)=>isMain(r['code'].toString())),true);
  },skip:!live,timeout:const Timeout(Duration(minutes:7)));
  test('industry and concept board directories and main-board constituents',()async{
    final m=DirectMarket();
    final industry=await m.loadBoards('industry');
    final concept=await m.loadBoards('concept');
    final members=await m.constituents(industry.first['code'] as String);
    print('industry: '+industry.length.toString()+' concept: '+concept.length.toString()+' board members: '+members.length.toString()+' quality: '+m.listingQuality.toString());
    expect(industry,isNotEmpty);expect(concept,isNotEmpty);
    expect(members,isNotEmpty);expect(m.listingQuality['b:'+industry.first['code'].toString()]?['complete'],true);expect(members.every((r)=>isMain(r['code'].toString())),true);
  },skip:!live,timeout:const Timeout(Duration(minutes:5)));
}
