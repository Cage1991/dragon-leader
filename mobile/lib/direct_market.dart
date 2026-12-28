import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

typedef DataRow=Map<String,dynamic>;
num? number(dynamic x){final n=x is num?x:num.tryParse('$x');return n!=null&&n.isFinite?n:null;}
bool isMain(String c,[String n=''])=>RegExp(r'^(60[0135]|00[0123])\d{3}$').hasMatch(c)&&!n.toUpperCase().contains('ST')&&!n.contains('退');
List<DataRow> listRows(dynamic x)=>x is List?x.whereType<Map>().map((r)=>Map<String,dynamic>.from(r)).toList():x is Map?listRows(x.values.toList()):[];
DateTime cnNow()=>DateTime.now().toUtc().add(const Duration(hours:8));
String day(DateTime t)=>t.toIso8601String().substring(0,10);
String? quoteTime(dynamic x){final n=number(x);return n==null||n<1000000000?null:DateTime.fromMillisecondsSinceEpoch(n.toInt()*1000,isUtc:true).add(const Duration(hours:8)).toIso8601String().substring(0,19).replaceAll('T',' ');}
String marketID(String c)=>(c.startsWith('6')?'1.':'0.')+c;
class DirectMarket {
  DirectMarket({http.Client? client}):client=client??http.Client();
  final http.Client client;
  static final instance=DirectMarket();
  static const host='push2.eastmoney.com',historyHost='push2his.eastmoney.com';
  static const fields='f2,f3,f5,f6,f8,f10,f12,f14,f15,f16,f17,f18,f104,f105,f124,f128,f136';
  final charts=<String,DataRow>{};
  final members=<String,List<DataRow>>{};
  final memberAt=<String,DateTime>{};
  final listingQuality=<String,DataRow>{};
  DataRow? last;
  DateTime? lastAt;
  Future<DataRow>? pending;
  Future<dynamic> json(Uri uri) async {
    final r=await client.get(uri,headers:{'Accept':'application/json, text/plain, */*','User-Agent':'Mozilla/5.0','Referer':'https://quote.eastmoney.com/'}).timeout(const Duration(seconds:8));
    if(r.statusCode!=200||r.bodyBytes.isEmpty||r.bodyBytes.length>12000000)throw StateError('行情源暂不可用 HTTP '+r.statusCode.toString());
    return jsonDecode(utf8.decode(r.bodyBytes));
  }
  Future<DataRow> page(String fs,int pn) async {
    for(int attempt=0;;attempt++){
      try{
        final j=await json(Uri.https(host,'/api/qt/clist/get',{'pn':'$pn','pz':'500','po':'1','np':'1','fltt':'2','invt':'2','fid':'f12','fs':fs.replaceAll('+',' '),'fields':fields}));
        if(j is! Map||j['data'] is! Map)throw StateError('无行情数据');
        return Map<String,dynamic>.from(j['data']);
      }catch(e){
        final msg=e.toString();
        final transient=e is TimeoutException||msg.contains('HTTP 502')||msg.contains('HTTP 503')||msg.contains('HTTP 504')||msg.contains('Connection reset');
        // Retry short-lived upstream/gateway errors with bounded backoff. Never
        // retry a 429, authentication denial, or malformed response.
        if(!transient||attempt>=2)rethrow;
        await Future<void>.delayed(Duration(seconds:2*(attempt+1)));
      }
    }
  }
  static DataRow? quote(DataRow q) {
    final code=(q['f12']??'').toString(),name=(q['f14']??'').toString();
    final p=number(q['f2']),prev=number(q['f18']),pct=number(q['f3']);
    if(!isMain(code,name)||name.isEmpty||p==null||prev==null||pct==null||p<=0||prev<=0||(100*(p/prev-1)-pct).abs()>.2)return null;
    return {'code':code,'name':name,'latest_price':p,'previous_close':prev,'change_pct':pct,'volume':number(q['f5']),
        'turnover_yuan':number(q['f6']),'turnover_pct':number(q['f8']),'volume_ratio':number(q['f10']),
        'open':number(q['f17']),'high':number(q['f15']),'low':number(q['f16']),'quote_time':quoteTime(q['f124']),
        'source':'东方财富公开行情','leader_score':0,'stage':'观察'};
  }
  static DataRow? board(DataRow q,String kind){
    final c=(q['f12']??'').toString(),n=(q['f14']??'').toString(),p=number(q['f3']),u=number(q['f104']),d=number(q['f105']);
    if(!RegExp(r'^BK\d+$').hasMatch(c)||n.isEmpty||p==null)return null;
    return {'kind':kind,'code':c,'name':n,'change_pct':p,'leading_stock':q['f128'],'up_breadth_pct':u!=null&&d!=null&&u+d>0?u/(u+d)*100:null,'quote_time':quoteTime(q['f124']),'source':'东方财富板块行情（含非主板成分）'};
  }
  Future<List<DataRow>> listing(String fs,DataRow? Function(DataRow) normalize,{int maxPages=100})async{
    final data=<String,DataRow>{},rawIds=<String>{};int expected=0,received=0,pages=0;String? problem;
    final started=DateTime.now();
    for(int p=1;p<=maxPages;p++){
      if(DateTime.now().difference(started).inSeconds>110){problem='分页时间预算已到';break;}
      try{
        final d=await page(fs,p),raw=listRows(d['diff']);expected=number(d['total'])?.toInt()??expected;pages=p;
        final before=rawIds.length;received+=raw.length;
        for(final item in raw){final code=item['f12']?.toString();if(code!=null)rawIds.add(code);final x=normalize(item);if(x!=null)data[x['code'] as String]=x;}
        if(raw.isEmpty||expected>0&&rawIds.length>=expected)break;
        if(rawIds.length==before){problem='重复分页，已停止';break;}
        if(expected<=0&&raw.length<500)break;
        await Future<void>.delayed(const Duration(milliseconds:1000));
      }catch(e){problem=e.toString();break;}
    }
    final quality={'expected':expected,'received':received,'unique':rawIds.length,'normalized':data.length,'pages':pages,'complete':expected>0&&rawIds.length>=expected&&problem==null,'error':problem};
    listingQuality[fs]=quality;
    if(data.isEmpty)throw StateError('行情列表未返回有效数据：'+(problem??'空列表'));
    return data.values.toList();
  }
  Future<List<DataRow>> constituents(String code)async{
    if(!RegExp(r'^BK\d+$').hasMatch(code))throw ArgumentError('板块代码无效');
    final t=memberAt[code];if(t!=null&&DateTime.now().difference(t).inSeconds<60)return members[code]!;
    final r=await listing('b:$code',quote,maxPages:50);members[code]=r;memberAt[code]=DateTime.now();return r;
  }
  Future<DataRow> lookup(String code)async{
    if(!isMain(code))throw ArgumentError('请输入沪深主板六位代码');
    final j=await json(Uri.https(host,'/api/qt/stock/get',{'secid':marketID(code),'fltt':'2','fields':'f43,f44,f45,f46,f47,f48,f57,f58,f60,f168,f170,f50,f86'}));
    final d=Map<String,dynamic>.from((j as Map)['data'] as Map);
    final q=quote({'f12':d['f57'],'f14':d['f58'],'f2':d['f43'],'f3':d['f170'],'f18':d['f60'],'f5':d['f47'],'f6':d['f48'],'f8':d['f168'],'f10':d['f50'],'f17':d['f46'],'f15':d['f44'],'f16':d['f45'],'f124':d['f86']});
    if(q==null)throw StateError('股票报价未知');return q;
  }
  Future<List<DataRow>?> limitPool(String date)async{
    try{
      final j=await json(Uri.https('push2ex.eastmoney.com','/getTopicZTPool',{'ut':'7eea3edcaed734bea9cbfc24409ed989','dpt':'wz.ztzt','Pageindex':'0','pagesize':'2000','sort':'fbt:asc','date':date.replaceAll('-','')}));
      final d=(j as Map)['data'];if(d is! Map||d['pool'] is! List||d['qdate']?.toString()!=date.replaceAll('-',''))return null;
      final raw=listRows(d['pool']);final total=number(d['tc']);if(total!=null&&raw.length<total)return null;
      return raw.where((r)=>isMain((r['c']??'').toString(),(r['n']??'').toString())).map((r)=><String,dynamic>{'code':r['c'].toString(),'name':r['n'],'consecutive_limit_ups':number(r['lbc']),'blast_count':number(r['zbc']),'first_limit_time':r['fbt'],'industry':r['hy']}).toList();
    }catch(_){return null;}
  }
  Future<DataRow> dashboard()=>pending??=_dashboard().whenComplete(()=>pending=null);
  Future<DataRow> _dashboard()async{
    if(lastAt!=null&&DateTime.now().difference(lastAt!).inSeconds<45&&last!=null)return last!;
    final sp=await SharedPreferences.getInstance();DataRow? old=last;
    if(old==null){try{old=Map<String,dynamic>.from(jsonDecode(sp.getString('standalone_cache')??'{}'));if(old.isEmpty)old=null;}catch(_){}}
    try{
      final errors=<String>[],stocks=<String,DataRow>{};
      int expected=0,received=0,unique=0;bool complete=true;
      for(final fs in ['m:0+t:6','m:1+t:2']){
        try{
          final a=await listing(fs,quote,maxPages:100);
          for(final r in a){stocks[r['code'] as String]=r;}
        }catch(e){errors.add(fs+'：'+e.toString());}
        final q=listingQuality[fs]??{};
        expected+=(number(q['expected'])??0).toInt();received+=(number(q['received'])??0).toInt();unique+=(number(q['unique'])??0).toInt();
        if(q['complete']!=true){complete=false;errors.add(fs+' 分页不完整：'+q.toString());}
      }
      if(stocks.isEmpty)throw StateError('公开行情未返回股票');
      if(expected<=0||unique<expected||stocks.length<1000)complete=false;
      final all=stocks.values.toList()..sort((a,b)=>(b['change_pct'] as num).compareTo(a['change_pct'] as num));
      final now=cnNow(),today=day(now),dates=all.map((r)=>r['quote_time']?.toString().substring(0,10)).whereType<String>().toSet().toList()..sort();
      final inSession=now.weekday<=5&&((now.hour==9&&now.minute>=30)||now.hour==10||(now.hour==11&&now.minute<=30)||(now.hour>=13&&now.hour<15));
      final fresh=all.where((r){final t=r['quote_time'];if(t is! String||!t.startsWith(today))return false;if(!inSession)return true;final parsed=DateTime.tryParse(t+'Z');return parsed!=null&&now.difference(parsed).inSeconds.abs()<=300;}).length>=all.length*.9;
      final ups=all.where((r)=>(r['change_pct'] as num)>0).length,downs=all.where((r)=>(r['change_pct'] as num)<0).length;
      final breadth=ups/all.length;
      final groups=<String,List<DataRow>>{};
      for(final k in ['industry','concept']){
        try{final fs=k=='industry'?'m:90+t:2':'m:90+t:3';groups[k]=await listing(fs,(r)=>board(r,k),maxPages:100);if(listingQuality[fs]?['complete']!=true){errors.add(k+' 目录分页未完整');groups[k]=groups[k]!.map((r)=>{...r,'partial':true}).toList();}}
        catch(_){groups[k]=listRows(old?[k+'_sectors']).map((r)=>{...r,'stale':true}).toList();errors.add(k=='industry'?'行业板块更新失败':'概念板块更新失败');}
      }
      final sectors=[...groups['industry']!,...groups['concept']!]..sort((a,b)=>(b['change_pct'] as num).compareTo(a['change_pct'] as num));
      final hot=<String,String>{};
      for(final b in sectors.where((r)=>r['stale']!=true&&r['partial']!=true&&(r['change_pct'] as num)>=2).take(4)){
        try{final code=b['code'] as String;final a=await constituents(code);if(listingQuality['b:$code']?['complete']==true){for(final r in a){hot[r['code'] as String]=b['name'] as String;}}else{errors.add((b['name'] as String)+' 成分分页不完整');}}catch(_){errors.add((b['name'] as String)+'成分未核验');}
      }
      bool? indexUp;String? priorDay;
      try{final h=listRows((await emChart('1.000001','daily'))['items']);final x=ma(h,5),y=ma(h,10),z=ma(h,20);if(x!=null&&y!=null&&z!=null)indexUp=x>y&&y>z;
        final prev=h.where((r)=>r['time'].toString().substring(0,10).compareTo(today)<0).toList();if(prev.isNotEmpty)priorDay=prev.last['time'].toString().substring(0,10);
      }catch(_){}
      final currentPool=fresh?await limitPool(today):null;
      final priorPool=priorDay!=null?await limitPool(priorDay):null;
      final limitByCode=<String,DataRow>{for(final r in currentPool??<DataRow>[])r['code'] as String:r};
      final priorReturns=<num>[];
      for(final r in priorPool??<DataRow>[]){final ch=number(stocks[r['code']]?['change_pct']);if(ch!=null)priorReturns.add(ch);}
      final profitEffect=complete&&fresh&&priorPool!=null&&priorPool.isNotEmpty&&priorReturns.length>=priorPool.length*.9?priorReturns.fold<num>(0,(sum,v)=>sum+v)/priorReturns.length:null;
      final scored=<DataRow>[];
      for(final r in all.take(50)){
        List<DataRow> h=[];
        if(scored.length<8){try{h=listRows((await chart(r['code'] as String,'daily'))['items']);}catch(_){}}
        scored.add(evaluate({...r,...(limitByCode[r['code']]??{}),'hot_board':hot[r['code']]},h,fresh:complete&&fresh,breadth:complete&&fresh?breadth:null,indexUp:indexUp,hot:hot.containsKey(r['code'])?true:null,profit:profitEffect,riskConfirmed:sp.getString('risk_confirmed_day')==today,now:now));
      }
      scored.sort((a,b)=>(b['leader_score'] as num).compareTo(a['leader_score'] as num));
      final result=<String,dynamic>{'stocks':scored,'stock_count':all.length,'limit_up_count':currentPool?.length,'limit_up_pool':currentPool??[],'industry_sectors':groups['industry'],'concept_sectors':groups['concept'],'sectors':sectors.take(30).toList(),
        'market_sentiment':{'phase':!complete||!fresh?'数据待核验':breadth>=.6?'上涨家数偏多':breadth>=.4?'分化':'下跌家数偏多','up_count':ups,'down_count':downs},
        'data_quality':{'quote_dates':dates,'computed_boards':sectors.where((r)=>r['stale']!=true).length,'expected_stocks':expected,'covered_stocks':all.length,'received_rows':received,'unique_raw_codes':unique,'listing_quality':Map<String,DataRow>.from(listingQuality),'partial_errors':errors},
        'data_source':'东方财富公开行情 · '+(complete?'分页完成':'部分股票')+' · '+(fresh?'日期已核验':'延迟/日期待核验'),
        'scanned_at':now.toIso8601String(),'warning':'免费接口可能限流；所有未知项不判通过。板块行情可能含非主板成分，点开查看主板成分。涨停统计与昨板溢价仅在日期和覆盖率符合时显示。 '+errors.join('；')};
      last=result;lastAt=DateTime.now();await sp.setString('standalone_cache',jsonEncode(result));return result;
    }catch(e){if(old!=null)return {...old,'stocks':listRows(old['stocks']).map((r)=>{...r,'strict':false,'stage':'旧缓存观察'}).toList(),'data_source':'旧缓存 · 非实时','warning':'数据源暂不可用，显示上次记录，不代表当前行情。'};rethrow;}
  }
  static double? ma(List<DataRow> h,int n){
    if(h.length<n)return null;final a=h.sublist(h.length-n).map((r)=>number(r['close'])).toList();
    if(a.any((x)=>x==null))return null;return a.fold<double>(0,(s,v)=>s+v!.toDouble())/n;
  }
  static DataRow evaluate(DataRow r,List<DataRow> h,{required bool fresh,double? breadth,bool? indexUp,bool? hot,num? profit,bool riskConfirmed=false,required DateTime now}){
    final a=h.isNotEmpty?h.last:null,b=h.length>=2?h[h.length-2]:null;
    final current=fresh&&a!=null&&a['time'].toString().startsWith(day(now));
    final o=number(a?['open']),c=number(a?['close']),v=number(a?['volume']),pv=number(b?['volume']),p=number(r['change_pct']);
    final x=ma(h,5),y=ma(h,10),z=ma(h,20);
    final mins=now.hour*60+now.minute;
    final elapsed=mins<570?0:mins<=690?mins-570:mins<780?120:mins<=900?120+mins-780:240;
    final projected=current&&v!=null&&elapsed>=15?v*240/elapsed:null;
    final rules=<String,bool?>{
      '情绪':breadth==null?null:breadth>=.6,
      '形态':current&&o!=null&&c!=null&&p!=null?c>o&&p>=3:null,
      '量能':current&&projected!=null&&pv!=null&&pv>0?projected>pv&&projected<=pv*1.5:null,
      '热点':hot,
      '均线':current&&x!=null&&y!=null&&z!=null&&c!=null?c>=x&&x>y&&y>z:null,
      '大盘':indexUp,
      '赚钱效应':profit==null?null:profit>0,
      '打板时间':fresh?now.weekday<=5&&((now.hour==9&&now.minute>=30)||(now.hour==10&&now.minute==0)):null,
      '仓位管理':riskConfirmed?true:null};
    final passed=rules.values.where((v)=>v==true).length,failed=rules.values.where((v)=>v==false).length,strict=fresh&&passed==rules.length;
    return {...r,'leader_score':(passed*100/rules.length).round(),'strict':strict,'stage':strict?'严格精选':'潜力观察',
      'risk_confirmed_manually':riskConfirmed,'projected_volume_ratio':projected!=null&&pv!=null&&pv>0?projected/pv:null,'yesterday_limit_premium':profit,'rules':rules.map((k,v)=>MapEntry(k,v==null?'待核验':v?'通过':'不通过')),'score_reasons':['$passed 项通过','$failed 项不通过',(rules.length-passed-failed).toString()+' 项待核验']};
  }
  static DataRow? bar(dynamic t,dynamic o,dynamic c,dynamic h,dynamic l,dynamic v){
    final raw='$t',open=number(o),close=number(c),high=number(h),low=number(l),volume=number(v);
    final time=RegExp(r'^\d{12}$').hasMatch(raw)?raw.substring(0,4)+'-'+raw.substring(4,6)+'-'+raw.substring(6,8)+' '+raw.substring(8,10)+':'+raw.substring(10,12):raw;
    if(DateTime.tryParse(time)==null||time.compareTo(day(cnNow())+' 23:59:59')>0||open==null||close==null||high==null||low==null||volume==null||open<=0||close<=0||low<=0||high<math.max(open,close)||low>math.min(open,close)||volume<0)return null;
    return {'time':time,'open':open,'close':close,'high':high,'low':low,'volume':volume};
  }
  static DataRow result(List<DataRow> b,String source,String period){
    final unique=<String,DataRow>{for(final r in b)r['time'] as String:r};var a=unique.values.toList()..sort((x,y)=>(x['time'] as String).compareTo(y['time'] as String));
    if(a.isEmpty)throw StateError('没有有效K线');
    if(period=='1'){final d=(a.last['time'] as String).substring(0,10);a=a.where((r)=>(r['time'] as String).startsWith(d)).toList();}
    return {'items':a,'source':source,'as_of':a.last['time'],'warning':'公开免费行情可能延迟 · 成交量：手 · 不复权','stale':false};
  }
  Future<DataRow> emChart(String id,String period)async{
    final k={'daily':'101','weekly':'102','monthly':'103','1':'1','5':'5','15':'15','30':'30','60':'60'}[period];
    if(k==null)throw ArgumentError('周期无效');
    final j=await json(Uri.https(historyHost,'/api/qt/stock/kline/get',{'secid':id,'klt':k,'fqt':'0','lmt':'240','end':'20500101','fields1':'f1,f2,f3,f4,f5,f6','fields2':'f51,f52,f53,f54,f55,f56,f57,f58,f59,f60,f61'}));
    final d=(j as Map)['data'];final a=d is Map?d['klines']:null;if(a is! List)throw StateError('日K源返回空数据');
    final b=<DataRow>[];for(final item in a){final f='$item'.split(',');if(f.length>=6){final x=bar(f[0],f[1],f[2],f[3],f[4],f[5]);if(x!=null)b.add(x);}}
    return result(b,'东方财富',period);
  }
  Future<DataRow> txChart(String code,String period)async{
    final sym=(code.startsWith('6')?'sh':'sz')+code;
    final daily=['daily','weekly','monthly'].contains(period),frame=period=='weekly'?'week':period=='monthly'?'month':'day';
    final key=daily?frame:'m$period';
    final u=daily?Uri.https('web.ifzq.gtimg.cn','/appstock/app/fqkline/get',{'param':sym+','+frame+',,,240,'}):Uri.https('ifzq.gtimg.cn','/appstock/app/kline/mkline',{'param':sym+','+key+',,320'});
    final j=await json(u);if(j is! Map||j['code']!=0)throw StateError('腾讯K线源不可用');
    final d=j['data'];final s=d is Map?d[sym]:null;final a=s is Map?s[key]:null;
    if(a is! List)throw StateError('腾讯周期无数据');
    final b=<DataRow>[];for(final item in a){if(item is List&&item.length>=6){final x=bar(item[0],item[1],item[2],item[3],item[4],item[5]);if(x!=null)b.add(x);}}
    return result(b,'腾讯财经',period);
  }
  Future<DataRow> chart(String code,String period)async{
    if(!isMain(code))throw ArgumentError('仅支持沪深主板');
    final k='$code:$period';
    try{DataRow r;try{r=await emChart(marketID(code),period);}catch(_){r=await txChart(code,period);}
      if(charts.length>=64)charts.remove(charts.keys.first);charts[k]=r;return r;
    }catch(e){if(charts.containsKey(k))return {...charts[k]!,'stale':true,'warning':'行情源不可用，展示上次成功数据'};rethrow;}
  }
  /// Historical single-stock technical subset only; no board/sentiment look-ahead,
  /// no real transactions. Signal on close; next session open to following close.
  static DataRow technicalBacktest(List<DataRow> bars){
    int count=0,wins=0;double sum=0;
    final events=<DataRow>[];
    for(int i=20;i+2<bars.length;i++){
      final h=bars.sublist(0,i+1),c=number(h.last['close']),o=number(h.last['open']),prev=number(h[i-1]['close']),v=number(h.last['volume']),pv=number(h[i-1]['volume']);
      final m5=ma(h,5),m10=ma(h,10),m20=ma(h,20);
      if(c==null||o==null||prev==null||prev<=0||v==null||pv==null||pv<=0||m5==null||m10==null||m20==null)continue;
      if(c<=o||c/prev<1.03||m5<=m10||m10<=m20||c<m5||v<=pv||v>pv*1.5)continue;
      final entry=number(bars[i+1]['open']),exit=number(bars[i+2]['close']);
      if(entry==null||entry<=0||exit==null)continue;
      final ret=(exit/entry-1)*100;count++;if(ret>0)wins++;sum+=ret;
      events.add({'observed':h.last['time'],'entry':bars[i+1]['time'],'exit':bars[i+2]['time'],'return_pct':ret});
      i+=2;
    }
    return {'count':count,'wins':wins,'average_pct':count==0?null:sum/count,'events':events};
  }
  static DataRow indicators(List<DataRow> h){
    final c=h.map((r)=>number(r['close'])?.toDouble()).whereType<double>().toList();
    if(c.length<26)return {};
    double ema12=c.first,ema26=c.first,dea=0,diff=0;
    for(final x in c.skip(1)){ema12=ema12*11/13+x*2/13;ema26=ema26*25/27+x*2/27;diff=ema12-ema26;dea=dea*.8+diff*.2;}
    double up=0,down=0;
    for(var i=c.length-14;i<c.length;i++){final d=c[i]-c[i-1];if(d>0){up+=d;}else{down-=d;}}
    final rsi=up+down==0?50.0:100*up/(up+down);
    double k=50,d=50;
    for(int i=8;i<h.length;i++){
      final span=h.sublist(i-8,i+1),hi=span.map((x)=>number(x['high'])??0).reduce(math.max),lo=span.map((x)=>number(x['low'])??0).reduce(math.min);
      final close=number(h[i]['close']);if(hi<=lo||close==null)continue;
      final rsv=(close-lo)/(hi-lo)*100;k=k*2/3+rsv/3;d=d*2/3+k/3;
    }
    return {'MACD':2*(diff-dea),'RSI14':rsi,'K':k,'D':d,'J':3*k-2*d};
  }

}
