import 'dart:async';
import 'dart:convert';
import 'market_data.dart' hide number;
import 'direct_market.dart';
import 'package:flutter/material.dart' hide DataRow;
import 'package:shared_preferences/shared_preferences.dart';

const upColor = Color(0xFFFF6378);
const downColor = Color(0xFF35C9A2);
const accent = Color(0xFF70A3FF);
String val(dynamic x) => x == null ? '—' : x.toString();
String pct(dynamic x) => x is num ? '${x >= 0 ? "+" : ""}${x.toStringAsFixed(2)}%' : '—';
Color direction(dynamic x) => x is num ? (x >= 0 ? upColor : downColor) : Colors.grey;
List<Map<String,dynamic>> rows(dynamic x) => x is List ? x.whereType<Map>().map((r)=>Map<String,dynamic>.from(r)).toList() : [];
String friendly(Object e) {
  final s=e.toString();
  if(s.contains('401')) return 'API Key 不正确，请检查连接设置。';
  if(s.contains('502')||s.contains('503')||s.contains('429')) return '行情源暂不可用，请稍后重试。';
  if(e is TimeoutException) return '连接超时，请检查网络或稍后刷新。';
  return '暂时无法获取数据，请检查连接后重试。';
}

void main()=>runApp(const DragonApp());
class DragonApp extends StatelessWidget {
  const DragonApp({super.key});
  @override Widget build(BuildContext context)=>MaterialApp(
    title:'龙头精选',debugShowCheckedModeBanner:false,
    theme:ThemeData(useMaterial3:true,brightness:Brightness.dark,
      colorScheme:ColorScheme.fromSeed(seedColor:accent,brightness:Brightness.dark),
      scaffoldBackgroundColor:const Color(0xFF10141D),
      cardTheme:const CardThemeData(color:Color(0xFF192231),elevation:0,margin:EdgeInsets.symmetric(vertical:4)),
      dividerColor:const Color(0xFF293548),
      appBarTheme:const AppBarTheme(backgroundColor:Color(0xFF10141D),centerTitle:false),
      inputDecorationTheme:const InputDecorationTheme(border:OutlineInputBorder())),
    home:const DashboardPage());
}
class DashboardPage extends StatefulWidget {
  const DashboardPage({super.key});
  @override State<DashboardPage> createState()=>_DashboardPageState();
}
class _DashboardPageState extends State<DashboardPage> with WidgetsBindingObserver {
  final _url=TextEditingController(),_key=TextEditingController();
  final _pages=PageController();
  int _page=0;
  bool _busy=false,_active=true,_industry=true;
  Timer? _timer;
  String _status='正在连接公开行情…';
  bool _strictOnly=true;
  Map<String,dynamic> _data={};
  List<String> _watch=[];
  final Map<String,Map<String,dynamic>> _watchRows={};
  @override void initState(){
    super.initState(); WidgetsBinding.instance.addObserver(this); _loadConfig();
    Popularity.instance.addListener(_rankChanged); Popularity.instance.refresh();
    _timer=Timer.periodic(const Duration(seconds:60),(_){if(_active){Popularity.instance.refresh();_request();}});
  }
  @override void didChangeAppLifecycleState(AppLifecycleState state){_active=state==AppLifecycleState.resumed;}
  void _rankChanged(){if(mounted)setState((){});}
  @override void dispose(){Popularity.instance.removeListener(_rankChanged);_timer?.cancel();WidgetsBinding.instance.removeObserver(this);_url.dispose();_key.dispose();_pages.dispose();super.dispose();}
  Future<void> _loadConfig() async {
    final p=await SharedPreferences.getInstance();
    if(!mounted)return;
    _url.text=p.getString('api_url')??'';
    _key.text=p.getString('api_key')??'';
    _watch=p.getStringList('watchlist')??[];
    try{
      for(final item in rows(jsonDecode(p.getString('watch_rows')??'[]'))){_watchRows[val(item['code'])]=item;}
    }catch(_){}
    try{final cached=jsonDecode(p.getString('standalone_cache')??'{}');if(cached is Map&&cached.isNotEmpty){_data=Map<String,dynamic>.from(cached);_status='本地缓存 · 正在更新';}}catch(_){}
    setState((){});
    await _request();
  }
  Future<void> _request({bool triggerScan=false}) async {
    if(_busy||!mounted)return;
    Popularity.instance.refresh();
    setState(()=>_busy=true);
    try{
      final data=await DirectMarket.instance.dashboard();
      if(!mounted)return;
      setState((){
        _data=data;_status=val(data['data_source']);
        for(final r in rows(data['stocks'])){if(_watch.contains(val(r['code'])))_watchRows[val(r['code'])]=r;}
      });
    }catch(e){if(mounted)setState(()=>_status='公开行情暂不可用 · 可搜索股票查看独立K线');}
    finally{if(mounted)setState(()=>_busy=false);}
  }
  Future<void> _search() async {
    final controller=TextEditingController();
    final code=await showDialog<String>(context:context,builder:(ctx)=>AlertDialog(title:const Text('搜索沪深主板'),
      content:TextField(controller:controller,autofocus:true,keyboardType:TextInputType.number,maxLength:6,decoration:const InputDecoration(labelText:'六位股票代码（如600000）')),
      actions:[TextButton(onPressed:()=>Navigator.pop(ctx),child:const Text('取消')),FilledButton(onPressed:()=>Navigator.pop(ctx,controller.text.trim()),child:const Text('查看'))]));
    controller.dispose();if(!mounted||code==null)return;
    if(!isMain(code)){ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content:Text('请输入沪深主板股票代码')));return;}
    DataRow r={'code':code,'name':code};
    try{r=await DirectMarket.instance.lookup(code);}catch(_){}
    if(!mounted)return;
    Navigator.push(context,MaterialPageRoute(builder:(_)=>StockChartPage(baseUrl:'',apiKey:'',stocks:[r],index:0)));
  }
  Future<void> _showBoard(Map<String,dynamic> b)async{
    final future=DirectMarket.instance.constituents(val(b['code']));
    await Navigator.push(context,MaterialPageRoute(builder:(ctx)=>Scaffold(appBar:AppBar(title:Text(val(b['name'])+' · 主板成分')),
      body:FutureBuilder<List<DataRow>>(future:future,builder:(context,snapshot){
        if(snapshot.connectionState!=ConnectionState.done)return const Center(child:CircularProgressIndicator());
        final list=snapshot.data??[];
        if(list.isEmpty)return const Center(child:Text('成分行情暂不可用，请返回重试'));
        return ListView.builder(itemCount:list.length,itemBuilder:(_,i)=>_stock(list[i],list));
      }))));
  }
  Future<void> _toggle(Map<String,dynamic> item) async {
    final code=val(item['code']);
    setState((){if(_watch.contains(code)){_watch.remove(code);_watchRows.remove(code);}else{_watch.add(code);_watchRows[code]=item;}});
    final p=await SharedPreferences.getInstance();await p.setStringList('watchlist',_watch);
    await p.setString('watch_rows',jsonEncode(_watchRows.values.toList()));
  }
  Future<void> _settings() async {
    final p=await SharedPreferences.getInstance();if(!mounted)return;
    final today=day(cnNow());bool checked=p.getString('risk_confirmed_day')==today;
    await showModalBottomSheet<void>(context:context,builder:(ctx)=>StatefulBuilder(builder:(ctx,setLocal)=>Padding(padding:const EdgeInsets.all(24),
      child:Column(mainAxisSize:MainAxisSize.min,crossAxisAlignment:CrossAxisAlignment.start,children:[
        const Text('独立行情模式',style:TextStyle(fontSize:22,fontWeight:FontWeight.bold)),const SizedBox(height:12),
        const Text('无需服务器地址或 API Key。前台目标每分钟刷新；受网络、限流和 Android 后台限制，不保证闭屏运行。'),
        const SizedBox(height:12),const Text('仓位管理必须自己确认；仅用于研究筛选，不连接证券账户，不自动交易。'),
        SwitchListTile(title:const Text('今日已核对自身仓位规则'),value:checked,onChanged:(v)async{
          setLocal(()=>checked=v);if(v){await p.setString('risk_confirmed_day',today);}else{await p.remove('risk_confirmed_day');}
          DirectMarket.instance.lastAt=null;
        }),FilledButton(onPressed:(){Navigator.pop(ctx);_request();},child:const Text('完成并刷新'))
      ]))));
  }
  Widget _metric(String label,dynamic value)=>Expanded(child:Card(child:Padding(padding:const EdgeInsets.all(12),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[Text(label,style:const TextStyle(color:Colors.white60,fontSize:12)),const SizedBox(height:8),Text(val(value),style:const TextStyle(fontSize:22,fontWeight:FontWeight.w700))]))));
  Widget _home(){
    final q=_data['data_quality'] is Map?_data['data_quality'] as Map:{};
    final m=_data['market_sentiment'] is Map?_data['market_sentiment'] as Map:{};
    return RefreshIndicator(onRefresh:()=>_request(),child:ListView(key:const PageStorageKey('market'),physics:const AlwaysScrollableScrollPhysics(),padding:const EdgeInsets.all(16),children:[
      Text('市场概览',style:Theme.of(context).textTheme.headlineSmall),
      const SizedBox(height:12),
      Row(children:[_metric('主板股票',_data['stock_count']),_metric('涨停家数',_data['limit_up_count'])]),
      Row(children:[_metric('板块已计算',q['computed_boards']),_metric('市场情绪',m['phase'])]),
      const SizedBox(height:12),Text('数据日期：${val(q['quote_dates'] is List?(q['quote_dates'] as List).join('、'):_data['scanned_at'])}'),
      if(_data['warning']!=null)Padding(padding:const EdgeInsets.symmetric(vertical:8),child:Text(val(_data['warning']),style:const TextStyle(color:Colors.white60,fontSize:12))),
      FilledButton.icon(onPressed:_search,icon:const Icon(Icons.search),label:const Text('搜索股票代码')), 
      const SizedBox(height:12),Text('领涨板块',style:Theme.of(context).textTheme.titleLarge),
      ...rows(_data['sectors']).take(3).map(_board),
      const SizedBox(height:14),Text('龙头候选',style:Theme.of(context).textTheme.titleLarge),
      ...rows(_data['stocks']).take(3).map((r)=>_stock(r,rows(_data['stocks']))),
    ]));
  }
  Widget _board(Map<String,dynamic> r)=>Card(child:ListTile(dense:true,onTap:()=>_showBoard(r),title:Text(val(r['name'])),
    subtitle:Text('上涨占比 ${pct(r['up_breadth_pct'])}',style:const TextStyle(fontSize:11,color:Colors.white54)),
    trailing:Text(pct(r['change_pct']),style:TextStyle(color:direction(r['change_pct']),fontSize:17,fontWeight:FontWeight.bold))));
  Widget _boards(){
    final all=rows(_data[_industry?'industry_sectors':'concept_sectors']).where((r)=>r['change_pct'] is num).toList()
      ..sort((a,b)=>(b['change_pct'] as num).compareTo(a['change_pct'] as num));
    final shown=all.isEmpty?rows(_data['sectors']).where((r)=>r['kind']==(_industry?'industry':'concept')).toList():all;
    return Column(children:[
      Padding(padding:const EdgeInsets.all(12),child:SegmentedButton<bool>(segments:const [
        ButtonSegment(value:true,label:Text('行业')),ButtonSegment(value:false,label:Text('概念'))],
        selected:{_industry},onSelectionChanged:(v)=>setState(()=>_industry=v.first))),
      Expanded(child:shown.isEmpty?const Center(child:Text('暂无已计算板块')):ListView.builder(key:PageStorageKey(_industry?'industry':'concept'),padding:const EdgeInsets.symmetric(horizontal:12),itemCount:shown.length,itemBuilder:(_,i)=>_board(shown[i])))
    ]);
  }
  Widget _stock(Map<String,dynamic> r,List<Map<String,dynamic>> list)=>Card(child:ListTile(dense:true,contentPadding:const EdgeInsets.only(left:12,right:0),
    title:Text(val(r['name']),style:const TextStyle(fontWeight:FontWeight.w600)),
    subtitle:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
      Text('${val(r['code'])} · ${val(r['latest_price'])} · ${val(r['leader_score'])}分',style:const TextStyle(fontSize:11,color:Colors.white54)),
      Text(Popularity.instance.label(val(r['code'])),style:TextStyle(fontSize:11,color:Popularity.instance.items.containsKey(val(r['code']))?const Color(0xFFFFC777):Colors.white38)),
    ]),
    trailing:Row(mainAxisSize:MainAxisSize.min,children:[Text(pct(r['change_pct']),style:TextStyle(color:direction(r['change_pct']),fontSize:16,fontWeight:FontWeight.bold)),
      IconButton(tooltip:'自选',onPressed:()=>_toggle(r),icon:Icon(_watch.contains(val(r['code']))?Icons.star:Icons.star_border,color:_watch.contains(val(r['code']))?Colors.amber:Colors.white54))]),
    onTap:()=>Navigator.push(context,MaterialPageRoute(builder:(_)=>StockChartPage(baseUrl:_url.text.trim(),apiKey:_key.text.trim(),stocks:list,index:list.indexWhere((x)=>x['code']==r['code']).clamp(0,list.length-1).toInt())))));
  Widget _stocks(bool watch){
    final live=rows(_data['stocks']);
    final list=watch?_watch.map((c)=>live.firstWhere((r)=>r['code']==c,orElse:()=>_watchRows[c]??<String,dynamic>{})).where((r)=>r.isNotEmpty).toList():_strictOnly?live.where((r)=>r['strict']==true).toList():live;
    return Column(children:[
      if(!watch)Padding(padding:const EdgeInsets.all(10),child:SegmentedButton<bool>(segments:const [ButtonSegment(value:true,label:Text('严格精选')),ButtonSegment(value:false,label:Text('潜力观察'))],selected:{_strictOnly},onSelectionChanged:(v)=>setState(()=>_strictOnly=v.first))),
      Padding(padding:const EdgeInsets.all(10),child:Text(watch?'自选 · 非候选池报价可能为旧记录':_strictOnly?'九项全部可核验并通过才入选，不为了凑数量放宽条件。':'评分按九要素通过数，待核验不计分。',style:const TextStyle(color:Colors.white60,fontSize:12))),
      Expanded(child:list.isEmpty?Center(child:Text(watch?'暂无自选股':_strictOnly?'暂无严格符合全部条件的股票':'暂无观察股票，等待行情')):ListView.builder(key:PageStorageKey(watch?'watch':'leaders'),padding:const EdgeInsets.all(12),itemCount:list.length,itemBuilder:(_,i)=>_stock(list[i],list)))
    ]);
  }
  @override Widget build(BuildContext context)=>Scaffold(
    appBar:AppBar(title:const Text('龙头精选',style:TextStyle(fontWeight:FontWeight.bold)),actions:[IconButton(tooltip:'搜索',onPressed:_search,icon:const Icon(Icons.search)),IconButton(tooltip:'刷新',onPressed:_busy?null:()=>_request(),icon:const Icon(Icons.refresh)),IconButton(tooltip:'扫描',onPressed:_busy?null:()=>_request(triggerScan:true),icon:const Icon(Icons.radar)),IconButton(tooltip:'设置',onPressed:_settings,icon:const Icon(Icons.settings_outlined))]),
    body:Column(children:[
      if(_busy)const LinearProgressIndicator(minHeight:2),
      Padding(padding:const EdgeInsets.symmetric(horizontal:16,vertical:4),child:Row(children:[const Icon(Icons.circle,size:8,color:accent),const SizedBox(width:8),Expanded(child:Text(_status,maxLines:2,overflow:TextOverflow.ellipsis,style:const TextStyle(fontSize:12,color:Colors.white70)))])),
      Padding(padding:const EdgeInsets.fromLTRB(16,2,16,6),child:Row(children:[const Icon(Icons.swipe,size:13,color:Colors.white38),const SizedBox(width:6),const Text('左右滑动切换栏目',style:TextStyle(fontSize:11,color:Colors.white38)),const Spacer(),Text(Popularity.instance.timestamp,style:const TextStyle(fontSize:10,color:Colors.white38))])),
      Expanded(child:PageView(controller:_pages,onPageChanged:(i)=>setState(()=>_page=i),children:[_home(),_boards(),_stocks(false),_stocks(true)]))
    ]),
    bottomNavigationBar:NavigationBar(selectedIndex:_page,onDestinationSelected:(i)=>_pages.animateToPage(i,duration:const Duration(milliseconds:240),curve:Curves.easeOut),destinations:const [
      NavigationDestination(icon:Icon(Icons.dashboard_outlined),label:'市场'),
      NavigationDestination(icon:Icon(Icons.radar),label:'板块'),
      NavigationDestination(icon:Icon(Icons.leaderboard_outlined),label:'龙头'),
      NavigationDestination(icon:Icon(Icons.star_border),label:'自选')
    ]));
}

class StockChartPage extends StatefulWidget{
  final String baseUrl,apiKey;
  final List<Map<String,dynamic>> stocks;
  final int index;
  const StockChartPage({super.key,required this.baseUrl,required this.apiKey,required this.stocks,required this.index});
  @override State<StockChartPage> createState()=>_StockChartPageState();
}
class _StockChartPageState extends State<StockChartPage>{
  late int _index;
  String _period='daily',_error='',_source='',_asOf='',_warning='';
  bool _loading=true;
  int _generation=0;
  List<Map<String,dynamic>> _bars=[];
  Timer? _refreshTimer;
  int? _selected;
  final Map<String,Map<String,dynamic>> _cache={};
  Map<String,dynamic> get stock=>widget.stocks[_index];
  String get code=>val(stock['code']);
  @override void initState(){super.initState();_index=widget.index;_load();Popularity.instance.addListener(_rankChanged);
    _refreshTimer=Timer.periodic(const Duration(seconds:60),(_){if(ModalRoute.of(context)?.isCurrent==true){_load();Popularity.instance.refresh();}});}
  void _rankChanged(){if(mounted)setState((){});}
  @override void dispose(){_refreshTimer?.cancel();Popularity.instance.removeListener(_rankChanged);super.dispose();}
  void _switch(int delta){
    final n=_index+delta;if(n<0||n>=widget.stocks.length)return;
    setState(()=>_index=n);_load();
  }
  void _show(Map<String,dynamic> data){
    _bars=rows(data['items']);_source=val(data['source']);_asOf=val(data['as_of']??(_bars.isNotEmpty?_bars.last['time']:null));_warning=val(data['warning']);
    if(data['stale']==true)_warning='旧缓存 · $_warning';
  }
  Future<void> _load() async {
    final generation=++_generation;
    final cacheKey='$code:$_period';
    final cached=_cache[cacheKey];
    setState((){_loading=true;_selected=null;_error='';_bars=[];_source='';_asOf='';_warning='';if(cached!=null){_show(cached);_warning='正在更新 · $_warning';}});
    try{
      final data=await DirectMarket.instance.chart(code,_period);
      if(rows(data['items']).isEmpty)throw Exception('empty');
      if(!mounted||generation!=_generation)return;
      if(_cache.length>=30)_cache.remove(_cache.keys.first);
      _cache[cacheKey]=data;setState(()=>_show(data));
    }catch(e){if(mounted&&generation==_generation)setState((){_error=friendly(e);if(_bars.isNotEmpty)_warning='保留上次成功数据 · $_warning';});}
    finally{if(mounted&&generation==_generation)setState(()=>_loading=false);}
  }
  Widget _backtestPanel(){
    final r=DirectMarket.technicalBacktest(_bars),events=rows(r['events']);
    final avg=r['average_pct'] as num?;
    return Card(child:ExpansionTile(title:const Text('技术子规则历史检验'),subtitle:Text('样本 '+val(r['count'])+' · 正收益 '+val(r['wins'])+' · 理论平均 '+(avg==null?'—':avg.toStringAsFixed(2)+'%')),
      children:[const Padding(padding:EdgeInsets.all(12),child:Text('仅以历史日K形态、量能、均线子规则进行单股检验。收盘观察，下一日开盘假设成交，再下一日收盘退出。未含费用、涨停无法成交、复权及全部九要素，不代表实际收益或完整策略回测。')),
        ...events.reversed.take(8).map((e)=>ListTile(dense:true,title:Text('观察 '+val(e['observed'])),subtitle:Text('假设持有 '+val(e['entry'])+' 至 '+val(e['exit'])),trailing:Text(pct(e['return_pct'])))) ]));
  }
  void _selectBar(double x,double width){if(_bars.isEmpty)return;setState(()=>_selected=((x-12)/(width-24)*_bars.length).floor().clamp(0,_bars.length-1));}
  @override Widget build(BuildContext context)=>Scaffold(
    appBar:AppBar(title:Text('${val(stock['name'])}  $code'),actions:[IconButton(onPressed:_index>0?()=>_switch(-1):null,icon:const Icon(Icons.chevron_left)),IconButton(onPressed:_index+1<widget.stocks.length?()=>_switch(1):null,icon:const Icon(Icons.chevron_right))]),
    body:GestureDetector(onHorizontalDragEnd:(d){final v=d.primaryVelocity??0;if(v.abs()>150)_switch(v<0?1:-1);},child:ListView(padding:const EdgeInsets.all(14),children:[
      Row(children:[Text(val(stock['latest_price']??(_bars.isNotEmpty?_bars.last['close']:null)),style:TextStyle(fontSize:34,fontWeight:FontWeight.bold,color:direction(stock['change_pct']))),const SizedBox(width:16),Text(pct(stock['change_pct']),style:TextStyle(fontSize:22,color:direction(stock['change_pct']))),const Spacer(),Text('${_index+1}/${widget.stocks.length}',style:const TextStyle(color:Colors.white54))]),
      Padding(padding:const EdgeInsets.symmetric(vertical:8),child:Text('${Popularity.instance.label(code)} · ${Popularity.instance.timestamp}',style:const TextStyle(color:Color(0xFFFFC777),fontSize:12))),
      const SizedBox(height:6),const Text('左右滑动切换股票',style:TextStyle(fontSize:12,color:Colors.white54)),
      const SizedBox(height:12),
      Wrap(spacing:6,runSpacing:4,children:['1','5','15','30','60','daily','weekly','monthly'].map((p)=>ChoiceChip(label:Text(p=='daily'?'日K':p=='weekly'?'周K':p=='monthly'?'月K':p=='1'?'分时':'${p}分'),selected:_period==p,onSelected:(_){if(_period!=p){setState(()=>_period=p);_load();}})).toList()),
      if(_loading)const LinearProgressIndicator(minHeight:2),
      if(_bars.isEmpty&&!_loading)Card(child:Padding(padding:const EdgeInsets.all(28),child:Column(children:[const Icon(Icons.cloud_off_outlined,size:38),const SizedBox(height:12),Text(_error.isEmpty?'暂无行情':_error,textAlign:TextAlign.center),const SizedBox(height:12),OutlinedButton.icon(onPressed:_load,icon:const Icon(Icons.refresh),label:const Text('重试'))]))),
      if(_bars.isNotEmpty)...[
        Text('$_source · $_asOf',style:const TextStyle(color:Colors.white70,fontSize:12)),
        if(_error.isNotEmpty)Text(_error,style:const TextStyle(color:Colors.amber)),
        Card(child:Padding(padding:const EdgeInsets.fromLTRB(8,12,8,4),child:Column(children:[
          LayoutBuilder(builder:(context,box)=>GestureDetector(onLongPressStart:(d)=>_selectBar(d.localPosition.dx,box.maxWidth),onLongPressMoveUpdate:(d)=>_selectBar(d.localPosition.dx,box.maxWidth),child:SizedBox(height:MediaQuery.sizeOf(context).height<700?200:250,child:CustomPaint(painter:OhlcPainter(_bars,daily:_period!='1',selected:_selected),child:const SizedBox.expand())))),
          SizedBox(height:65,child:CustomPaint(painter:VolumePainter(_bars,selected:_selected),child:const SizedBox.expand())),
          Row(mainAxisAlignment:MainAxisAlignment.spaceBetween,children:[Text(val(_bars.first['time']),style:const TextStyle(fontSize:10,color:Colors.white54)),Text(val(_bars.last['time']),style:const TextStyle(fontSize:10,color:Colors.white54))])
        ]))),
        Text('成交量：手 · ${_bars.length} 根',style:const TextStyle(fontSize:12,color:Colors.white54)),
        if(_period!='1')Text('MA5 '+val(DirectMarket.ma(_bars,5)?.toStringAsFixed(2))+'  MA10 '+val(DirectMarket.ma(_bars,10)?.toStringAsFixed(2))+'  MA20 '+val(DirectMarket.ma(_bars,20)?.toStringAsFixed(2)),style:const TextStyle(fontSize:12,color:Colors.white70)),
        if(_period!='1')Wrap(spacing:12,children:DirectMarket.indicators(_bars).entries.map((e)=>Text(e.key+' '+(e.value as num).toStringAsFixed(2),style:const TextStyle(color:Colors.white70,fontSize:11))).toList()),
        if(_period=='daily')_backtestPanel(),
        Text(_warning,style:const TextStyle(fontSize:12,color:Colors.white54)),
        const SizedBox(height:10),
        Card(child:ListTile(title:Text(_selected==null?'最近一根 · 长按图表查看':'${val(_bars[_selected!]['time'])}'),subtitle:Text('开 ${val(_bars[_selected??(_bars.length-1)]['open'])}  高 ${val(_bars[_selected??(_bars.length-1)]['high'])}  低 ${val(_bars[_selected??(_bars.length-1)]['low'])}  收 ${val(_bars[_selected??(_bars.length-1)]['close'])}'),trailing:Text('量 ${val(_bars[_selected??(_bars.length-1)]['volume'])} 手'))),
      ],
      if(stock['rules'] is Map)Card(child:Padding(padding:const EdgeInsets.all(12),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[Text('华哥九要素 · '+val(stock['stage']),style:const TextStyle(fontSize:18,fontWeight:FontWeight.bold)),...((stock['rules'] as Map).entries.map((e)=>ListTile(dense:true,title:Text(val(e.key)),trailing:Text(val(e.value),style:TextStyle(color:e.value=='通过'?upColor:e.value=='不通过'?downColor:Colors.amber)))))]))),
      const SizedBox(height:12),const Text('规则评分仅用于研究观察，不构成买卖信号。',style:TextStyle(fontSize:12,color:Colors.white54))
    ])));
}

class VolumePainter extends CustomPainter {
  final List<Map<String,dynamic>> bars;
  final int? selected;
  VolumePainter(this.bars,{this.selected});
  @override void paint(Canvas canvas,Size size){
    if(bars.isEmpty)return;double maxV=0;
    for(final b in bars){final v=b['volume'];if(v is num&&v>maxV)maxV=v.toDouble();}
    if(maxV<=0)return;
    final step=(size.width-24)/bars.length;
    for(var i=0;i<bars.length;i++){
      final b=bars[i],v=b['volume'];if(v is! num||v<0)continue;
      final h=v/maxV*size.height,up=(b['close'] as num?)??0;
      if(i==selected)canvas.drawLine(Offset(12+(i+.5)*step,0),Offset(12+(i+.5)*step,size.height),Paint()..color=Colors.white54);
      final p=Paint()..color=up>=((b['open'] as num?)??0)?upColor:downColor;
      canvas.drawRect(Rect.fromLTWH(12+i*step,size.height-h,step*.75,h),p);
    }
  }
  @override bool shouldRepaint(covariant VolumePainter oldDelegate)=>oldDelegate.bars!=bars||oldDelegate.selected!=selected;
}
class OhlcPainter extends CustomPainter {
  final List<Map<String,dynamic>> bars;
  final bool daily;
  final int? selected;
  OhlcPainter(this.bars,{required this.daily,this.selected});
  @override
  void paint(Canvas canvas,Size size){
    if(bars.isEmpty)return;
    final values=<double>[];
    for(final b in bars){for(final k in ['high','low','close']){final v=(b[k] as num?)?.toDouble();if(v!=null&&v.isFinite)values.add(v);}}
    if(values.isEmpty)return;
    final lo=values.reduce((a,b)=>a<b?a:b), hi=values.reduce((a,b)=>a>b?a:b);
    final span=(hi-lo).abs()<0.000001?1.0:(hi-lo)*1.12;
    final min=lo-span*.06,max=hi+span*.06;
    const left=12.0,right=12.0,top=16.0,bottom=22.0;
    final plotW=size.width-left-right,plotH=size.height-top-bottom;
    double y(double v)=>top+(max-v)/(max-min)*plotH;
    final grid=Paint()..color=Colors.grey.withOpacity(.25)..strokeWidth=.7;
    final textStyle=TextStyle(color:Colors.white54,fontSize:10);
    for(var i=0;i<5;i++){final yy=top+plotH*i/4;canvas.drawLine(Offset(left,yy),Offset(size.width-right,yy),grid);final val=max-(max-min)*i/4;final tp=TextPainter(text:TextSpan(text:val.toStringAsFixed(2),style:textStyle),textDirection:TextDirection.ltr)..layout();tp.paint(canvas,Offset(left+2,yy-12));}
    final step=plotW/bars.length, bodyW=(step*.62).clamp(1.0,9.0);
    final wick=Paint()..strokeWidth=1;
    for(var i=0;i<bars.length;i++){
      final b=bars[i],o=(b['open'] as num?)?.toDouble(),c=(b['close'] as num?)?.toDouble(),h=(b['high'] as num?)?.toDouble(),l=(b['low'] as num?)?.toDouble();
      if(o==null||c==null||h==null||l==null)continue;
      final x=left+step*(i+.5),up=c>=o;
      final color=up?upColor:downColor;
      wick.color=color;
      if(daily)canvas.drawLine(Offset(x,y(h)),Offset(x,y(l)),wick);
      if(i==selected){canvas.drawLine(Offset(x,0),Offset(x,size.height),Paint()..color=Colors.white54..strokeWidth=1);canvas.drawCircle(Offset(x,y(c)),3,Paint()..color=accent);}
      if(daily){final p=Paint()..color=color;final yo=y(o),yc=y(c);final rect=Rect.fromLTRB(x-bodyW/2,yo<yc?yo:yc,x+bodyW/2,yo>yc?yo:yc);canvas.drawRect(rect.height<1?Rect.fromLTRB(x-bodyW/2,y(o)-.5,x+bodyW/2,y(o)+.5):rect,p);}
      else if(i>0){final prev=(bars[i-1]['close'] as num?)?.toDouble();if(prev!=null){final line=Paint()..color=accent..strokeWidth=1.6;canvas.drawLine(Offset(left+step*(i-.5),y(prev)),Offset(x,y(c)),line);}}
    }
      if(daily){
      for(final pair in [(5,Colors.orangeAccent),(10,Colors.lightBlueAccent),(20,Colors.purpleAccent)]){
        final n=pair.$1,pen=Paint()..color=pair.$2..strokeWidth=1.0;Offset? prior;
        for(int i=n-1;i<bars.length;i++){
          final avg=DirectMarket.ma(bars.sublist(0,i+1),n);
          if(avg==null)continue;
          final p=Offset(left+step*(i+.5),y(avg));
          if(prior!=null)canvas.drawLine(prior,p,pen);
          prior=p;
        }
      }
    }
  }
  @override
  bool shouldRepaint(covariant OhlcPainter old)=>old.bars!=bars||old.daily!=daily||old.selected!=selected;
}

