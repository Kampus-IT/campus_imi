part of 'indoor_map_screen.dart';

enum _ViewMode {
  flat('2D'), axon('2.5D'), orbit('3D');
  const _ViewMode(this.label);
  final String label;
}

class _Solid {
  final List<Offset> vertices;
  final String? id;
  final bool stairs;
  _Solid(this.vertices, this.id, this.stairs);
  late final Rect bounds = (Path()..addPolygon(vertices,true)).getBounds();
}

// Parsed only when a raised view is requested. Reject unsupported shapes
// rather than approximating rooms by their rectangular bounds.
class _Mesh {
  final List<_Solid> slabs = [], rooms = [];
  _Mesh(String svg) {
    final root = XmlDocument.parse(svg).rootElement;
    final view = root.getAttribute('viewBox')!.trim().split(RegExp(r'[ ,]+')).map(double.parse).toList();
    final number = RegExp(r'-?(?:\d+\.?\d*|\.\d+)');
    for (final group in root.findElements('g')) {
      final type = group.getAttribute('id');
      if (!['floor','rooms','stairs'].contains(type)) continue;
      for (final el in group.childElements) {
        final id = el.getAttribute('id') ?? '';
        if (type == 'rooms' && !id.startsWith('room-')) continue;
        if (type == 'floor' && el.getAttribute('stroke') == 'none') continue;
        final d = el.getAttribute('d') ?? '';
        if (!RegExp(r'^M[\d., L\s-]+Z$').hasMatch(d.trim())) {
          throw const FormatException('Unsupported map contour');
        }
        final v = number.allMatches(d).map((m)=>double.parse(m[0]!)).toList();
        if (v.length < 6 || v.length.isOdd) throw const FormatException();
        final solid = _Solid([
          for (var i=0;i<v.length;i+=2) Offset(v[i]-view[0],v[i+1]-view[1]),
        ], type == 'rooms' ? id.substring(5) : null, type == 'stairs');
        (type == 'floor' ? slabs : rooms).add(solid);
      }
    }
    if (slabs.isEmpty || rooms.isEmpty) throw const FormatException();
  }
}

class _Volume extends StatefulWidget {
  final FloorPlan plan;
  final int floor;
  final List<int> floors;
  final String Function(int) asset;
  final RoomShape? active;
  final List<Offset>? route;
  final _ViewMode mode;
  final ValueChanged<RoomShape?> select;
  final ValueChanged<int> switchFloor;
  final VoidCallback fallback;
  const _Volume({required this.plan,required this.floor,required this.floors,
    required this.asset,required this.active,required this.route,required this.mode,
    required this.select,required this.switchFloor,required this.fallback});

  @override
  State<_Volume> createState()=>_VolumeState();
}

typedef _Hit = ({Path shape,int floor,String? id});

class _VolumeState extends State<_Volume> {
  final hits = <_Hit>[];
  final meshes = <int,_Mesh>{};
  bool stack = false, loading = false, simplified = false, panMode = false;
  double yaw = -.32, tilt = .74, zoom = 1, initialZoom = 1;
  Offset pan = Offset.zero, last = Offset.zero;
  int slow = 0;
  bool get orbit => widget.mode == _ViewMode.orbit;

  @override
  void initState(){
    super.initState();
    prepare();
    WidgetsBinding.instance.addTimingsCallback(timings);
  }

  void timings(List<FrameTiming> frames) {
    if (!mounted || simplified) return;
    for(final f in frames){
      slow = f.rasterDuration.inMilliseconds > 30 || f.buildDuration.inMilliseconds > 30
          ? slow+1 : 0;
      if(slow>=5){
        setState(()=>simplified=true);
        return;
      }
    }
  }

  void prepare(){
    try {
      final mesh = meshes.putIfAbsent(widget.floor,()=>_Mesh(widget.plan.svg));
      if(mesh.rooms.where((s)=>s.id!=null).length!=widget.plan.rooms.length) {
        throw const FormatException();
      }
    } catch (_) {
      WidgetsBinding.instance.addPostFrameCallback((_){if(mounted) widget.fallback();});
    }
  }

  @override
  void didUpdateWidget(_Volume old){
    super.didUpdateWidget(old);
    if(old.plan!=widget.plan || old.mode!=widget.mode || old.active!=widget.active ||
        old.route!=widget.route){
      prepare();
      stack=false;
      reset();
    }
  }

  @override
  void dispose(){
    WidgetsBinding.instance.removeTimingsCallback(timings);
    super.dispose();
  }

  bool focus = true;
  void reset(){
    zoom=1; pan=Offset.zero; yaw=-.32; tilt=.74; focus=true;
  }

  Future<void> layers() async {
    if(stack){setState((){stack=false;reset();});return;}
    setState(()=>loading=true);
    try {
      for(final floor in widget.floors){
        if(meshes.containsKey(floor)) continue;
        final svg=await rootBundle.loadString(widget.asset(floor));
        if(!mounted || !orbit) return;
        meshes[floor]=_Mesh(svg);
        await WidgetsBinding.instance.endOfFrame;
        if(!mounted || !orbit) return;
      }
      setState((){stack=true;reset();tilt=1.08;});
    } catch (_) {
      if(mounted) ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content:Text('Не удалось загрузить остальные этажи')));
    } finally {
      if(mounted) setState(()=>loading=false);
    }
  }

  void scale(double factor,Offset pivot){
    final next=(zoom*factor).clamp(.35,14.0).toDouble();
    pan=pivot+(pan-pivot)*(next/zoom);
    zoom=next;
  }

  @override
  Widget build(BuildContext context){
    if(!meshes.containsKey(widget.floor)) return const SizedBox.shrink();
    final center = widget.plan.size.center(Offset.zero);
    final dark = Theme.of(context).brightness==Brightness.dark;
    Widget control(IconData icon,String label,VoidCallback? fn)=>IconButton(
      tooltip:label,icon:Icon(icon,size:21),onPressed:fn);
    return LayoutBuilder(builder:(context,c){
      final middle=c.biggest.center(Offset.zero);
      return Stack(fit:StackFit.expand,children:[
        Listener(onPointerSignal:(e){
          if(e is PointerScrollEvent) setState(()=>scale(e.scrollDelta.dy<0?1.14:1/1.14,e.localPosition-middle));
        },child:GestureDetector(
          key:const ValueKey('volume-viewport'),behavior:HitTestBehavior.opaque,
          onTapUp:(d){
            for(final hit in hits.reversed){
              if(!hit.shape.contains(d.localPosition)) continue;
              if(stack){
                setState((){stack=false;reset();});
                if(hit.floor!=widget.floor) widget.switchFloor(hit.floor);
              } else if(hit.id!=null){
                widget.select(widget.plan.byNumber(hit.id!));
              } else {widget.select(null);}
              return;
            }
            if(!stack) widget.select(null);
          },
          onScaleStart:(d){last=d.localFocalPoint;initialZoom=zoom;},
          onScaleUpdate:(d)=>setState((){
            final delta=d.localFocalPoint-last;
            if(d.pointerCount>1){
              scale(initialZoom*d.scale/zoom,last-middle);
              pan+=delta;
            } else if(orbit && !panMode){
              yaw+=delta.dx*.009;
              tilt=(tilt+delta.dy*.006).clamp(.18,1.25).toDouble();
            } else {pan+=delta;}
            last=d.localFocalPoint;
          }),
          child:RepaintBoundary(child:CustomPaint(painter:_VolumePainter(
            meshes:stack?Map.of(meshes):{widget.floor:meshes[widget.floor]!},
            floor:widget.floor,center:center,active:widget.active,route:widget.route,
            orbit:orbit,yaw:yaw,tilt:tilt,zoom:zoom,pan:pan,focus:focus,
            simplified:simplified,dark:dark,hits:hits))),
        )),
        Positioned(bottom:6,left:6,right:6,child:Align(alignment:Alignment.centerRight,
          child:Material(color:Theme.of(context).colorScheme.surface,
            borderRadius:BorderRadius.circular(15),
            child:SingleChildScrollView(scrollDirection:Axis.horizontal,child:Row(mainAxisSize:MainAxisSize.min,children:[
              if(orbit && widget.floors.length>1)
                control(stack?Icons.layers_clear_outlined:Icons.layers_outlined,
                  stack?'Один этаж':'Все этажи',loading?null:layers),
              if(orbit) control(panMode?Icons.pan_tool_outlined:Icons.rotate_90_degrees_ccw,
                panMode?'Включить вращение':'Включить перемещение',()=>setState(()=>panMode=!panMode)),
              control(Icons.remove,'Отдалить',()=>setState(()=>scale(1/1.4,Offset.zero))),
              control(Icons.add,'Приблизить',()=>setState(()=>scale(1.4,Offset.zero))),
              control(Icons.fit_screen,'Общий вид',()=>setState((){reset();focus=false;if(stack) tilt=1.08;})),
            ]))))),
        if(loading) const Positioned(top:0,left:0,right:0,child:LinearProgressIndicator()),
      ]);
    });
  }
}

class _VolumePainter extends CustomPainter {
  final Map<int,_Mesh> meshes;
  final int floor;
  final Offset center,pan;
  final RoomShape? active;
  final List<Offset>? route;
  final bool orbit,focus,simplified,dark;
  final double yaw,tilt,zoom;
  final List<_Hit> hits;
  _VolumePainter({required this.meshes,required this.floor,required this.center,
    required this.active,required this.route,required this.orbit,required this.yaw,
    required this.tilt,required this.zoom,required this.pan,required this.focus,
    required this.simplified,required this.dark,required this.hits});

  @override
  void paint(Canvas canvas,Size size){
    hits.clear();
    if(size.isEmpty) return;
    final stack=meshes.length>1;
    final levels=meshes.keys.toList()..sort();
    final cs=math.cos(yaw), sn=math.sin(yaw), ct=math.cos(tilt), st=math.sin(tilt);
    final distance=center.distance*4+levels.length*250;
    final gap=center.dy*1.35;
    double depth(Offset p)=>(p.dx-center.dx)*sn+(p.dy-center.dy)*cs;
    Offset project(Offset p,double z){
      final x=(p.dx-center.dx)*cs-(p.dy-center.dy)*sn;
      final y=depth(p);
      final perspective=orbit ? distance/math.max(distance*.25,distance-y*st-z*ct) : 1.0;
      return Offset(x,y*ct-z*st)*perspective;
    }
    double height(int index)=>(index-(levels.length-1)/2)*gap;
    Rect? bounds;
    void include(Offset p){
      final r=Rect.fromPoints(p,p);
      bounds=bounds?.expandToInclude(r)??r;
    }
    for(final z in [height(0)-12,height(levels.length-1)+44]){
      for(final p in [Offset.zero,Offset(center.dx*2,0),Offset(0,center.dy*2),center*2]){
        include(project(p,z));
      }
    }
    var box=bounds!;
    if(focus && !stack && (route?.isNotEmpty??false)){
      bounds=null;
      for(final p in route!){include(project(p,28));}
      box=bounds!.inflate(90);
    } else if(focus && !stack && active!=null){
      box=Rect.fromCenter(center:project(active!.center,35),
        width:math.max(390.0,active!.bounds.width*2),height:math.max(290.0,active!.bounds.height*2));
    }
    final scale=zoom*math.max(.001,math.min((size.width-28)/box.width,
        math.max(20.0,size.height-125)/box.height));
    Offset screen(Offset p,double z)=>size.center(Offset.zero)+pan+(project(p,z)-box.center)*scale;
    final paint=Paint()..strokeJoin=StrokeJoin.round;
    void fill(Path shape,Color color){
      canvas.drawPath(shape,paint..style=PaintingStyle.fill..color=color);
    }
    void line(Path shape,Color color,double width){
      canvas.drawPath(shape,paint..style=PaintingStyle.stroke..strokeWidth=width..color=color);
    }
    void label(String text,Offset pos,Color color,{bool tag=false}){
      final tp=TextPainter(text:TextSpan(text:text,style:TextStyle(color:color,
          fontSize:tag?13:11,fontWeight:FontWeight.w700)),textDirection:TextDirection.ltr)..layout();
      final r=Rect.fromCenter(center:pos,width:tp.width+12,height:tp.height+6);
      if(tag) canvas.drawRRect(RRect.fromRectAndRadius(r,const Radius.circular(7)),
          Paint()..color=MapStyle.signal);
      tp.paint(canvas,pos-Offset(tp.width/2,tp.height/2));
      tp.dispose();
    }
    canvas.drawRect(Offset.zero & size,Paint()..color=dark?const Color(0xff152337):const Color(0xffe9eff6));
    for(var i=0;i<levels.length;i++){
      final f=levels[i], mesh=meshes[f]!;
      final z=height(i);
      final current=f==floor;
      final sheet=dark?const Color(0xff354960):const Color(0xfffcfdff);
      final slab=Path()..fillType=PathFillType.nonZero;
      for(final shape in mesh.slabs){
        final pts=shape.vertices.map((p)=>screen(p,z)).toList();
        final path=Path()..addPolygon(pts,true);
        if(!simplified) canvas.drawShadow(path,const Color(0x66223755),5,false);
        fill(path.shift(Offset(0,math.max(2.0,scale*10*st))),const Color(0xff8298b1));
        slab.addPath(path,Offset.zero);
      }
      fill(slab,sheet);
      line(slab,current?MapStyle.signal:const Color(0xff8aa0bb),current?1.6:1);
      hits.add((shape:slab,floor:f,id:null));
      final solids=[...mesh.rooms]..sort((a,b)=>depth(a.bounds.center).compareTo(depth(b.bounds.center)));
      for(final s in solids){
        final selected=current && s.id!=null && s.id==active?.number;
        final top=z+(selected?42.0:s.stairs?7.0:24.0);
        final vertices=s.vertices;
        final roof=vertices.map((p)=>screen(p,top)).toList();
        final shape=Path()..addPolygon(roof,true);
        if(!shape.getBounds().inflate(60*scale).overlaps(Offset.zero & size)) continue;
        final color=selected?MapStyle.signal:s.stairs?const Color(0xffffc678):
            !current?const Color(0xffc1cedb):dark?const Color(0xff688ab3):const Color(0xffc9dff9);
        if(!simplified || current){
          final base=vertices.map((p)=>screen(p,z)).toList();
          for(int k=0;k<vertices.length;k++){
            final n=(k+1)%vertices.length;
            final wall=Path()..addPolygon([base[k],base[n],roof[n],roof[k]],true);
            final edge=roof[n]-roof[k];
            final shade=.18+.22*edge.dy.abs()/math.max(1.0,edge.distance);
            fill(wall,Color.lerp(color,MapStyle.ink,shade)!);
            hits.add((shape:wall,floor:f,id:s.id));
          }
        }
        fill(shape,color);
        line(shape,selected?Colors.white:const Color(0xff7893b2),selected?2:.85);
        hits.add((shape:shape,floor:f,id:s.id));
        if(!stack && s.id!=null && !selected && !simplified &&
            shape.getBounds().width>s.id!.length*8+5 && shape.getBounds().height>17){
          label(s.id!,screen(s.bounds.center,top),dark?Colors.white:MapStyle.ink);
        }
      }
      if(current && route!=null){
        _RoutePainter(route!.map((p)=>screen(p,z+27)).toList(),1).paint(canvas,size);
      }
      if(stack){
        final r=slab.getBounds();
        label('$f',Offset(r.left+9,r.center.dy),Colors.white,tag:true);
      } else if(active!=null){
        label(active!.number,screen(active!.center,z+42),Colors.white,tag:true);
      }
    }
  }

  @override
  bool shouldRepaint(_VolumePainter old)=>old.yaw!=yaw || old.tilt!=tilt ||
      old.pan!=pan || old.zoom!=zoom || old.active!=active || old.route!=route ||
      old.floor!=floor || old.orbit!=orbit || old.dark!=dark || old.focus!=focus ||
      old.simplified!=simplified || meshes.length!=old.meshes.length ||
      old.meshes[floor]!=meshes[floor];
}
