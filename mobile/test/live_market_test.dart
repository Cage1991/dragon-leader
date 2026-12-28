import 'package:flutter_test/flutter_test.dart';
import 'package:dragon_leader/direct_market.dart';
const live=bool.fromEnvironment('LIVE_MARKET_TEST');
void main(){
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
}
