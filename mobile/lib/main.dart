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
      ));}),
      const Padding(padding:EdgeInsets.only(top:24),child:Text('风险提示：评分仅为观察排序，不构成买卖建议。')),
    ])),
  );
}
