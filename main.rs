#![forbid(unsafe_code)]
use loom_compiler::{Options, libraries::Libraries};
use loom_runtime::{
    access::AccessHost,
    layout::{box_model::Size, engine::TextAnswer, page::{TextHost, TextItem}},
    model::{SlotId, Trust},
    page::{Page, Scroll, Surface},
    session::{Input,Event},
};
use std::{hint::black_box, time::Instant};

struct Host;
impl AccessHost for Host {}
impl TextHost for Host {
    fn text(&mut self, item: TextItem<'_>, _: f64) -> TextAnswer {
        TextAnswer { size: Size { width: item.text.chars().count() as f64 * 8., height: 16. }, reusable: true }
    }
    fn segment_width(&mut self, label: &str, _: f32) -> Option<f64> {
        Some(label.chars().count() as f64 * 8.)
    }
    fn image(&mut self, _: &str) -> Size { Size::default() }
}

fn document(source: &str) -> Vec<u8> {
    loom_compiler::compile(source, &Options {
        trust: loom_compiler::Trust::App, prelude: None, libraries: &Libraries::standard(),
        resolver: None, source_id: None, lints: false, pixels: false,
    }).unwrap().document.encoded().unwrap()
}

fn source(kind: &str) -> String {
    if kind == "grid" {
        let kit = std::fs::read_to_string("Tests/Fixtures/scenes/kit.loom").unwrap();
        return std::fs::read_to_string("Tests/Fixtures/scenes/media-grid-fling.loom").unwrap()
            .replace("import \"./kit.loom\"", &kit);
    }
    if kind == "separate" {
        return std::fs::read_to_string("Tests/Fixtures/row-pin-next-list.loom").unwrap()
            .replace("Rect()", "Rect().fill(.red)") + r#".fillWidth().fillHeight().id("grid")"#;
    }
    if kind == "toggles" {
        return r#"state big = false
        ScrollView { List(spacing: 0) { for i in range(3000) key i {
            if i % 60 == 0 { Rect().fill(.blue).frame(height: big ? 28 : 24).sticky() }
            Rect().fill(.red).frame(height: 42).fillWidth().id("r\(i)")
        } } }.fillWidth().fillHeight().id("grid")"#.to_owned();
    }
    if kind == "mixed" {
        let sections = (0..12).map(|k| format!(r#"for i in range(25) key i {{ Rect().fill(.blue).frame(height: 40).fillWidth().id("n{k}-\(i)") }}"#)).collect::<Vec<_>>().join("\n");
        return format!(r#"ScrollView {{ List(spacing: 0) {{
            for i in range(34) key i {{ Rect().fill(.red).frame(height: 40).fillWidth().sticky(i == 0).id("a\(i)") }}
            {sections}
        }} }}.fillWidth().fillHeight().id("grid")"#);
    }
    if kind == "shared" {
        return r#"ScrollView { List(spacing: 0) {
            for i in range(24) key i { Rect().fill(.red).frame(height: 40).fillWidth().sticky(i == 0).id("a\(i)") }
            for i in range(120) key i { Rect().fill(.blue).frame(height: 40).fillWidth().sticky(i % 40 == 0).id("b\(i)") }
        } }.fillWidth().fillHeight().id("grid")"#.to_owned();
    }
    if kind == "raised" {return source("sticky").replace(".id(\"r", ".zIndex(i % 3).id(\"r")}
    let head = match kind {
        "plain" => "",
        "sticky" => "if i % 60 == 0 { Rect().frame(height: 24).sticky() }",
        "double" => "if i % 60 == 0 { Rect().frame(height: 24).sticky(); Rect().frame(height: 24).sticky() }",
        _ => panic!("case")
    };
    format!(r#"
        ScrollView {{ List(spacing: 0) {{ for i in range(3000) key i {{
            {head}
            Rect().frame(height: 42).fillWidth().id("r\(i)")
        }} }} }}.fillWidth().fillHeight().id("grid")"#)
}

fn main() {
    let args: Vec<_> = std::env::args().skip(1).collect();
    let (kind, scene, steps, warm) = (&args[0], args[1]=="scene", args[2].parse::<usize>().unwrap(), 48);
    let sweep = args.get(3).is_some_and(|s|s=="sweep");
    let idle = args.get(3).is_some_and(|s|s=="idle");
    let toggle = kind=="toggles";
    use std::io::Write;
    let mut trace=std::env::var("TRACE_FILE").ok().map(|name| std::io::BufWriter::new(std::fs::File::create(name).unwrap()));
    let source=source(kind);
    let bytes = if kind == "grid" { document(&source) } else { document(&source.replace("Rect().frame","Rect().fill(.red).frame")) };
    if let Ok(path) = std::env::var("LOOM_SOURCE") {
        std::fs::write(path, if kind=="grid"{ source.clone() } else {source.replace("Rect().frame","Rect().fill(.red).frame")}).unwrap();
    }
    let grid = kind=="grid";
    let size = Size { width: if grid { 640. } else { 360. }, height: 600. };
    let mut surface = Surface { viewport: size, now: 1., renders_frames: true, ..Surface::default() };
    let records = (0..if grid { 1800 } else { 0 }).map(|i| [
        ("id",Input::Int(i)),("header",Input::Bool(i%151==0)),("title",Input::Text("January")),
        ("photo",Input::Text("photo")),("hue",Input::Int(210)),("video",Input::Bool(i%11==1)),("duration",Input::Text("0:14"))
    ]).collect::<Vec<_>>();
    let items = records.iter().map(|r|Input::Record(r)).collect::<Vec<_>>();
    let mut state = Vec::new();
    if grid { state.push((SlotId(0),Input::List(&items))) }
    let start = Instant::now();
    let mut page = Page::open_bytes(&bytes, Trust::App,&state,&[], surface,&mut Host).unwrap();
    let opened = start.elapsed().as_nanos();
    page.set_scene_only(scene);
    let instance=page.named_instance("grid").expect("visible scroll");
    let mut times=Vec::with_capacity(steps);
    let mut sum=0u64;
    let mut observed=[f64::MAX,f64::MIN];
    let mut previous = page.session().revision();
    let mut windows = if std::env::var_os("WINDOW_STEPS").is_some() {Some(Vec::<u64>::with_capacity(steps))} else {None};
    for i in 0..steps+warm {
        surface.now += 1./60.;
        let distance=if i!=0 && args.get(3).is_some_and(|s|s=="walk") { if (i/980)%2==0 {1.} else {-1.} } else if i!=0 && args.get(3).is_some_and(|s|s=="shifted") { [0.25, 1.25, 14., -0.5, 0.125, -1.5, -0.375, 64., -128., 64., -1., 1.][i%12] } else if i==0 {if grid {138.} else if trace.is_some(){0.}else{138.}} else if sweep { if (i/128)%2==0 {28.} else {-28.} } else if i%2==1 {1.} else {-1.};
        let actions=[Event::Set(SlotId(0), Input::Bool(i%2==0))];
        let scroll=[Scroll{instance,distance}];
        let events=if toggle && !idle {&actions[..]} else {&[]};
        let scrolls=if idle && i>=warm {&[]} else {&scroll[..]};
        let now=Instant::now();
        let data=page.step(events,scrolls,surface,&mut Host).unwrap();
        black_box(data.display);
        let ns=now.elapsed().as_nanos() as u64;
        let e=data.layout.element(instance as usize).unwrap();
        let y=data.layout.layout.tree.offset(e).y;
        if let Some(output)=&mut trace {
            if kind=="grid" && i>=warm && i<warm+4 {
                if let Some(scene)=data.display.drawing() {
                    println!("grid scroll {} {} commands, {} kept, {} rows",i,scene.commands.len(),scene.kept_commands(),scene.replayed_rows);
                }
            }
            writeln!(output,"rev={} offsets={:?}", data.session.revision(), data.session.reused_instances()).unwrap();
            for node in data.session.instances() {
                if let Some(row) = node.row_index {
                    writeln!(output,"{:?} {:?} {:?} {}",node.identity,node.parent,node.row_key,row).unwrap();
                }
            }
            writeln!(output,"{} {:?} {:?} {:?} {:?}",i, y, data.display.layers,data.display.ops,data.display.drawing().map(|scene| &scene.commands)).unwrap();
        }
        let rev=data.session.revision();
        if let Some(steps)=windows.as_mut() && i>=warm && rev!=previous {
            steps.push(ns);
        }
        previous=rev;
        if i>=warm {
            times.push(ns);
            observed[0]=observed[0].min(y);
            observed[1]=observed[1].max(y);
            sum=sum.rotate_left(1)^y.to_bits()^(data.display.ops.len() as u64);
        }
    }
    assert!(idle || steps==0 || observed[1]>observed[0],"{kind} offset {observed:?}");
    if let Some(mut changed)=windows {
        let n=changed.len();
        if n>0 {
            changed.sort_unstable();
            println!("revisions={} midpoint={} tail={} high={} worst={}",n,changed[(n-1)/2],changed[(n-1)*95/100],changed[(n-1)*99/100],changed[n-1]);
        }
    }
    times.sort_unstable();
    let p=|i:usize|times.get(steps.saturating_sub(1)*i/100).copied().unwrap_or_default();
    println!("result {} {} {} {} open={} min={} p50={} p95={} p99={} max={} check={} offsets={:?}",
             kind, args[1],steps, args.get(3).map_or("stable", String::as_str),opened,p(0),p(50),p(95),p(99),p(100),sum,observed);
}

