import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/services.dart';
import '../utils/map_room_catalog.dart';
import 'map_data.dart';
import 'map_paths.dart';
import 'indoor_map_screen.dart' show NavGraph;

class AdminMapScreen extends StatelessWidget {
  const AdminMapScreen({super.key});
  Future<void> open(BuildContext context, MapBuilding b) async {
    try {
      final token = await FirebaseAuth.instance.currentUser?.getIdTokenResult(true);
      if (!context.mounted) return;
      if (token?.claims?['admin'] == true && token?.claims?['email_verified'] == true) {
        await Navigator.push(context,MaterialPageRoute(builder: (_) => _BuildingEditor(b)));
        return;
      }
    } catch (_) {
      // Fail closed when the server cannot confirm the administrator claim.
    }
    if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content:Text('Не удалось подтвердить права администратора')));
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Карта кампуса')),
    body: ListView(children: [
      for (final b in kMapBuildings)
        ListTile(title: Text(b.name), subtitle: Text(b.address),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => open(context,b)),
    ]),
  );
}

class _BuildingEditor extends StatefulWidget {
  final MapBuilding building;
  const _BuildingEditor(this.building);
  @override
  State<_BuildingEditor> createState() => _EditorState();
}

class _EditorState extends State<_BuildingEditor> {
  MapBuilding get b => widget.building;
  late final catalog = MapRoomCatalog.load(b.id,b.floors);
  late final config = mapDocs(b.id).doc('_paths');
  late final stream = config.snapshots();
  String query = '';

  void message(String text) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text(text)));
  }

  Future<void> edit(MapRoomEntry entry) async {
    try {
      final ref = mapDocs(b.id).doc(roomDoc(entry.floor,entry.number));
      final snap = await ref.get(const GetOptions(source:Source.server));
      final legacy = snap.exists ? null : await mapDocs(b.id).doc(entry.number).get();
      final data = snap.data() ?? legacy?.data() ?? {};
      if (!mounted) return;
      var title = (data['title'] ?? entry.displayTitle).toString();
      var dept = (data['department'] ?? entry.department).toString();
      var desc = (data['description'] ?? entry.description).toString();
      var closed = data['closed'] == true;
      final save = await showDialog<bool>(context:context,builder:(ctx) =>
        StatefulBuilder(builder:(ctx,update) => AlertDialog(
          title:Text('${entry.number} · ${entry.floor} этаж'),
          content:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,children:[
            TextFormField(initialValue:title,maxLength:100,decoration:const InputDecoration(labelText:'Название'),onChanged:(s)=>title=s),
            TextFormField(initialValue:dept,maxLength:120,decoration:const InputDecoration(labelText:'Подразделение'),onChanged:(s)=>dept=s),
            TextFormField(initialValue:desc,maxLength:600,maxLines:3,decoration:const InputDecoration(labelText:'Описание и доступность'),onChanged:(s)=>desc=s),
            SwitchListTile(title:const Text('Временно закрыто'),value:closed,onChanged:(v)=>update(()=>closed=v)),
            TextButton.icon(icon:const Icon(Icons.copy),label:const Text('Скопировать ссылку для QR'),
              onPressed:() async {
                await Clipboard.setData(ClipboardData(text:MapMark(b,entry.floor,entry.number).url.toString()));
                message('Ссылка скопирована');
              }),
          ])),
          actions:[
            TextButton(onPressed:()=>Navigator.pop(ctx),child:const Text('Отмена')),
            FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:const Text('Сохранить')),
          ],
        )));
      if (save != true || !mounted) return;
      if (title.trim().isEmpty) return message('Введите название');
      await FirebaseFirestore.instance.runTransaction((tx) async {
        final current = await tx.get(ref);
        if (current.exists != snap.exists || current.data()?['revision'] != snap.data()?['revision']) {
          throw StateError('conflict');
        }
        tx.set(ref,{'title':title.trim(),'department':dept.trim(),'description':desc.trim(),
          'closed':closed,'revision':FieldValue.increment(1)},SetOptions(merge:true));
      });
      message('Карточка сохранена');
    } catch (_) { message('Проверьте сеть и права администратора. Откройте карточку заново.'); }
  }

  Future<void> change(MapLink link, bool remove) async {
    try {
      await config.set({'links':remove ? FieldValue.arrayRemove([link.data]) :
          FieldValue.arrayUnion([link.data])},SetOptions(merge:true));
      message(remove ? 'Участок удалён' : 'Участок сохранён');
    } catch (_) { message('Не удалось обновить переходы'); }
  }

  Future<void> add() async {
    final nodes = <int,NavGraph>{};
    for (final f in b.floors) {
      final graph = await NavGraph.load('assets/maps/${b.id}_f${f}_nav.json');
      if (graph != null) nodes[f]=graph;
    }
    if (!mounted || nodes.isEmpty) return;
    var f = nodes.keys.first, g = nodes.keys.last;
    String? a, z;
    var label = '', kind = f==g ? 'passage' : 'stairs';
    var verified = false;
    final link = await showDialog<MapLink>(context:context,builder:(ctx) =>
      StatefulBuilder(builder:(ctx,update) {
        Widget pick<T>(String title,T? value,Map<T,String> options,void Function(T) select) =>
          DropdownButtonFormField<T>(key:ValueKey((title,value)),initialValue:value,isExpanded:true,
            decoration:InputDecoration(labelText:title),
            items:[for(final e in options.entries) DropdownMenuItem(value:e.key,child:Text(e.value,overflow:TextOverflow.ellipsis))],
            onChanged:(v){if(v!=null) update((){select(v);verified=false;});});
        final floors = {for(final n in nodes.keys)n:'Этаж $n'};
        Map<String,String> points(int n) => {for(final id in nodes[n]!.nodes.keys)
          if(kind=='stairs' ? id.startsWith('stairs-') : !id.startsWith('stairs-'))
            id:'$id · ${nodes[n]!.nodes[id]!.dx.round()}, ${nodes[n]!.nodes[id]!.dy.round()}'};
        void reset(){a=null;z=null;kind=f==g?'passage':'stairs';}
        return AlertDialog(title:const Text('Подтверждение участка'),
          content:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,children:[
            pick<int>('Откуда',f,floors,(v){f=v;reset();}),
            pick<int>('Куда',g,floors,(v){g=v;reset();}),
            pick<String>('Вид',kind,f==g?{'passage':'Проход без ступеней'}:
              {'stairs':'Лестница','lift':'Лифт','ramp':'Пандус'},(v){kind=v;a=null;z=null;}),
            pick<String>('Узел А',a,points(f),(v)=>a=v),
            pick<String>('Узел Б',z,points(g),(v)=>z=v),
            TextFormField(maxLength:80,decoration:const InputDecoration(labelText:'Ориентир'),onChanged:(v)=>update((){label=v;verified=false;})),
            CheckboxListTile(contentPadding:EdgeInsets.zero,value:verified,
              title:Text(kind=='stairs'?'Проверил оба конца лестницы и проход в обе стороны':
                'Проверил весь участок в обе стороны без ступеней, включая подходы'),
              onChanged:(v)=>update(()=>verified=v==true)),
          ])),
          actions:[TextButton(onPressed:()=>Navigator.pop(ctx),child:const Text('Отмена')),
            FilledButton(onPressed: !verified || label.trim().isEmpty || a==null || z==null ||
              (f==g && (a==z || nodes[f]!.route(a!,z!)==null)) ? null :
              ()=>Navigator.pop(ctx,MapLink((f,a!),(g,z!),kind,label.trim())),child:const Text('Добавить'))]);
      }));
    if(link!=null && mounted) await change(link,false);
  }

  @override
  Widget build(BuildContext context) => DefaultTabController(length:2,child:Scaffold(
    appBar:AppBar(title:Text(b.name),bottom:const TabBar(tabs:[Tab(text:'Помещения'),Tab(text:'Переходы')])),
    body:TabBarView(children:[
      Column(children:[
        Padding(padding:const EdgeInsets.all(12),child:TextField(decoration:const InputDecoration(labelText:'Номер или название'),onChanged:(s)=>setState(()=>query=mapRoomKey(s)))),
        Expanded(child:FutureBuilder<MapRoomCatalog>(future:catalog,builder:(ctx,s){
          if(!s.hasData) return const Center(child:CircularProgressIndicator());
          final rows=s.data!.entries.where((r)=>mapRoomKey('${r.number} ${r.displayTitle}').contains(query)).toList();
          return ListView.builder(itemCount:rows.length,itemBuilder:(_,i){
            final r=rows[i];
            return ListTile(title:Text('${r.number} · ${r.displayTitle}'),subtitle:Text('${r.floor} этаж'),
              trailing:const Icon(Icons.edit_outlined),onTap:()=>edit(r));
          });
        })),
      ]),
      ListView(children:[
        ListTile(leading:const Icon(Icons.add),title:const Text('Добавить проверенный участок'),onTap:add),
        StreamBuilder<DocumentSnapshot<Map<String,dynamic>>>(stream:stream,builder:(ctx,s){
          if(s.hasError) return const Text('Нет доступа к списку');
          if(!s.hasData) return const LinearProgressIndicator();
          final links=MapLink.decode(s.data!.data()?['links']);
          return Column(children:[
            if(links.isEmpty) const ListTile(title:Text('Подтверждённых участков пока нет')),
            for(final l in links) ListTile(title:Text(l.label),
              subtitle:Text('${l.a.$1} эт. ${l.a.$2} ↔ ${l.b.$1} эт. ${l.b.$2}'),
              trailing:IconButton(icon:const Icon(Icons.delete_outline),tooltip:'Удалить участок',onPressed:() async {
                final ok=await showDialog<bool>(context:context,builder:(c)=>AlertDialog(title:Text('Удалить «${l.label}»?'),actions:[
                  TextButton(onPressed:()=>Navigator.pop(c),child:const Text('Отмена')),
                  TextButton(onPressed:()=>Navigator.pop(c,true),child:const Text('Удалить'))]));
                if(ok==true && mounted) await change(l,true);
              })),
          ]);
        }),
      ]),
    ]),
  ));
}
