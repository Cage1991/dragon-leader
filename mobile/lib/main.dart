import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

void main() => runApp(const DragonApp());

class DragonApp extends StatelessWidget {
  const DragonApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
    title: '龙头战法',
    theme: ThemeData(colorSchemeSeed: const Color(0xFFB42318), useMaterial3: true),
    home: const DashboardPage(),
  );
}

class DashboardPage extends StatefulWidget {
  const DashboardPage({super.key});
  @override
  State<DashboardPage> createState() => _DashboardPageState();
}

class _DashboardPageState extends State<DashboardPage> {
  final _url = TextEditingController();
  final _key = TextEditingController();
  bool _busy = false;
  String _status = '请先配置后台地址和 API Key';
  List<dynamic> _sectors = [];
  List<dynamic> _stocks = [];
  String _sentiment = '等待扫描';

  @override
  void initState() { super.initState(); _loadConfig(); }

  Future<void> _loadConfig() async {
    final p = await SharedPreferences.getInstance();
    _url.text = p.getString('api_url') ?? '';
    _key.text = p.getString('api_key') ?? '';
  }

  Future<void> _saveConfig() async {
    final p = await SharedPreferences.getInstance();
    await p.setString('api_url',_url.text.trim());
    await p.setString('api_key',_key.text.trim());
  }

  Future<void> _request({bool triggerScan=false}) async {
    if (_busy) return;
    setState(() { _busy=true; _status='正在连接后台…'; });
    try {
      await _saveConfig();
      final base=_url.text.trim().replaceAll(RegExp(r'/$'),'');
      final uri=Uri.parse('$base/api/v1/${triggerScan?'scan':'dashboard'}');
      final response=triggerScan
        ? await http.post(uri,headers:{'X-API-Key':_key.text.trim()}).timeout(const Duration(seconds:30))
        : await http.get(uri,headers:{'X-API-Key':_key.text.trim()}).timeout(const Duration(seconds:20));
      if(response.statusCode!=200) throw Exception('HTTP ${response.statusCode}: ${response.body}');
      final data=jsonDecode(response.body) as Map<String,dynamic>;
      if(!mounted) return;
      setState(() {
        _sectors=(data['sectors'] as List?)??[];
        _stocks=(data['stocks'] as List?)??[];
        _sentiment=((data['market_sentiment'] as Map?)?['phase']??'数据不足').toString();
        _status='连接成功 · ${data['scanned_at']??'等待扫描'} · ${data['data_source']??'数据源状态未知'}';
      });
    } catch(e) { if(mounted) setState(()=>_status='连接失败：$e'); }
    finally { if(mounted) setState(()=>_busy=false); }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('龙头战法 · 监测终端')),
    body: RefreshIndicator(onRefresh:()=>_request(),child:ListView(padding:const EdgeInsets.all(16),children:[
      TextField(controller:_url,decoration:const InputDecoration(labelText:'后台 API 地址',hintText:'https://api.example.com')),
      TextField(controller:_key,obscureText:true,decoration:const InputDecoration(labelText:'API Key')),
      const SizedBox(height:12),
      Wrap(spacing:10,children:[
        FilledButton(onPressed:_busy?null:()=>_request(),child:const Text('刷新数据')),
        OutlinedButton(onPressed:_busy?null:()=>_request(triggerScan:true),child:const Text('立即扫描')),
      ]),
      const SizedBox(height:12),Text(_status,style:Theme.of(context).textTheme.bodySmall),
      const SizedBox(height:8),Text('市场情绪：$_sentiment',style:Theme.of(context).textTheme.titleMedium),
      const SizedBox(height:12),Text('板块热度排行',style:Theme.of(context).textTheme.titleLarge),
      if(_sectors.isEmpty) const Padding(padding:EdgeInsets.symmetric(vertical:32),child:Center(child:Text('暂无数据。连接后台后下拉刷新。'))),
      ..._sectors.map((item){final s=item as Map<String,dynamic>;final pct=s['change_pct'];return Card(child:ListTile(
        title:Text('${s['name']??'-'}'),
        subtitle:Text('热度分 ${s['heat_score']??'-'} · 上涨宽度 ${s['up_breadth_pct']??'暂无'}'),
        trailing:Text(pct==null?'--':'${pct>0?'+':''}$pct%',style:TextStyle(fontWeight:FontWeight.bold,color:(pct is num&&pct>=0)?Colors.red:Colors.green)),
      ));}),
      const SizedBox(height:18),Text('龙头候选观察（规则评分）',style:Theme.of(context).textTheme.titleLarge),
      const Text('分数仅用于排序观察，不代表买入信号。'),
      ..._stocks.take(30).map((item){final s=item as Map<String,dynamic>;return Card(child:ListTile(
        title:Text('${s['name']??'-'}  ${s['code']??''}'),
        subtitle:Text('${s['stage']??'观察'} · 涨幅 ${s['change_pct']??'--'}% · ${((s['score_reasons'] as List?)??[]).join('、')}'),
        trailing:Text('${s['leader_score']??'--'}分',style:const TextStyle(fontWeight:FontWeight.bold)),
        onTap:()=>Navigator.of(context).push(MaterialPageRoute(builder:(_)=>StockChartPage(baseUrl:_url.text.trim(),apiKey:_key.text.trim(),code:'${s['code']}',name:'${s['name']}'))),
      ));}),
      const Padding(padding:EdgeInsets.only(top:24),child:Text('风险提示：评分仅为观察排序，不构成买卖建议。')),
    ])),
  );
}


class StockChartPage extends StatefulWidget {
  final String baseUrl, apiKey, code, name;
  const StockChartPage({super.key,required this.baseUrl,required this.apiKey,required this.code,required this.name});
  @override
  State<StockChartPage> createState()=>_StockChartPageState();
}

class _StockChartPageState extends State<StockChartPage> {
  bool _daily=false, _loading=true;
  String _period='1', _error='';
  List<Map<String,dynamic>> _bars=[];
  @override
  void initState(){super.initState();_load();}
  Future<void> _load() async {
    setState(()=>_loading=true);
    try {
      final path=_daily
        ? '/api/v1/stocks/${widget.code}/daily'
        : '/api/v1/stocks/${widget.code}/intraday?period=$_period';
      final response=await http.get(Uri.parse('${widget.baseUrl.replaceAll(RegExp(r'/$'),'')}$path'),headers:{'X-API-Key':widget.apiKey}).timeout(const Duration(seconds:25));
      if(response.statusCode!=200) throw Exception('HTTP ${response.statusCode}: ${response.body}');
      final body=jsonDecode(response.body) as Map<String,dynamic>;
      final rows=(body['items'] as List? ?? []).cast<Map>().map((e)=>Map<String,dynamic>.from(e)).toList();
      if(mounted)setState(()=>_bars=rows);
    } catch(e){if(mounted)setState(()=>_error=e.toString());}
    finally{if(mounted)setState(()=>_loading=false);}
  }
  @override
  Widget build(BuildContext context)=>Scaffold(
    appBar:AppBar(title:Text('${widget.name} · ${widget.code}')),
    body:ListView(padding:const EdgeInsets.all(16),children:[
      SegmentedButton<bool>(segments:const [ButtonSegment(value:false,label:Text('分时')),ButtonSegment(value:true,label:Text('日K'))],selected:{_daily},onSelectionChanged:(v){setState(()=>_daily=v.first);_load();}),
      if(!_daily) Padding(padding:const EdgeInsets.symmetric(vertical:12),child:Wrap(spacing:8,children:['1','5','15','30','60'].map((p)=>ChoiceChip(label:Text('$p分钟'),selected:_period==p,onSelected:(_){setState(()=>_period=p);_load();})).toList())),
      const SizedBox(height:12),
      if(_loading) const Center(child:Padding(padding:EdgeInsets.all(32),child:CircularProgressIndicator())),
      if(_error.isNotEmpty) Text('数据加载失败：$_error'),
      if(!_loading&&_error.isEmpty&&_bars.isEmpty) const Text('当前没有可用K线数据。'),
      if(_bars.isNotEmpty) SizedBox(height:280,child:CustomPaint(painter:OhlcPainter(_bars,daily:_daily),child:const SizedBox.expand())),
      if(_bars.isNotEmpty) Text('共 ${_bars.length} 根 · 数据源：东方财富公开接口（AKShare）',style:Theme.of(context).textTheme.bodySmall),
      if(_bars.isNotEmpty) const Text('提示：行情可能延迟或缺失；图表仅供研究观察，不构成买卖建议。',style:TextStyle(fontSize:12)),
      if(_bars.isNotEmpty) ..._bars.reversed.take(8).map((b)=>ListTile(dense:true,title:Text('${b['time']}'),subtitle:Text('开 ${b['open']}  高 ${b['high']}  低 ${b['low']}  收 ${b['close']}'),trailing:Text('量 ${b['volume']??'--'}'))),
    ]),
  );
}

class OhlcPainter extends CustomPainter {
  final List<Map<String,dynamic>> bars;
  final bool daily;
  OhlcPainter(this.bars,{required this.daily});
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
    final textStyle=TextStyle(color:Colors.grey.shade600,fontSize:10);
    for(var i=0;i<5;i++){final yy=top+plotH*i/4;canvas.drawLine(Offset(left,yy),Offset(size.width-right,yy),grid);final val=max-(max-min)*i/4;final tp=TextPainter(text:TextSpan(text:val.toStringAsFixed(2),style:textStyle),textDirection:TextDirection.ltr)..layout();tp.paint(canvas,Offset(left+2,yy-12));}
    final step=plotW/bars.length, bodyW=(step*.62).clamp(1.0,9.0);
    final wick=Paint()..strokeWidth=1;
    for(var i=0;i<bars.length;i++){
      final b=bars[i],o=(b['open'] as num?)?.toDouble(),c=(b['close'] as num?)?.toDouble(),h=(b['high'] as num?)?.toDouble(),l=(b['low'] as num?)?.toDouble();
      if(o==null||c==null||h==null||l==null)continue;
      final x=left+step*(i+.5),up=c>=o;
      final color=up?Colors.red:Colors.green;
      wick.color=color;
      canvas.drawLine(Offset(x,y(h)),Offset(x,y(l)),wick);
      if(daily){final p=Paint()..color=color;final yo=y(o),yc=y(c);final rect=Rect.fromLTRB(x-bodyW/2,yo<yc?yo:yc,x+bodyW/2,yo>yc?yo:yc);canvas.drawRect(rect.height<1?Rect.fromLTRB(x-bodyW/2,y(o)-.5,x+bodyW/2,y(o)+.5):rect,p);}
      else if(i>0){final prev=(bars[i-1]['close'] as num?)?.toDouble();if(prev!=null){final line=Paint()..color=Colors.blue..strokeWidth=1.6;canvas.drawLine(Offset(left+step*(i-.5),y(prev)),Offset(x,y(c)),line);}}
    }
  }
  @override
  bool shouldRepaint(covariant OhlcPainter old)=>old.bars!=bars||old.daily!=daily;
}
