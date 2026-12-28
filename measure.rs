#![forbid(unsafe_code)]
use loom_runtime::{
    access::AccessHost,
    host::Effect,
    layout::{
        box_model::Size,
        engine::TextAnswer,
        page::{TextHost, TextItem},
        tree::Kind,
    },
    model::{Trust, Value},
    page::{Page, Scroll, Surface},
    session::{Event, Input},
};

struct Host;

impl AccessHost for Host {}
impl TextHost for Host {
    fn text(&mut self, _: TextItem<'_>, _: f64) -> TextAnswer {
        TextAnswer { size: Size { width: 8., height: 16. }, reusable: true }
    }

    fn image(&mut self, _: &str) -> Size {
        Size::default()
    }
}

struct List<'a> {
    page: Page<'a>,
    surface: Surface,
    scroll: u32,
}

impl List<'_> {
    fn asks(&mut self, events: &[Event<'_>], distance: f64) -> Vec<(String, i64)> {
        self.surface.now += 1. / 60.;
        let scrolls = [Scroll { instance: self.scroll, distance }];
        let scrolls = if distance == 0. { &scrolls[..0] } else { &scrolls };
        let shown = self.page.step(events, scrolls, self.surface, &mut Host).unwrap();
        let values = shown.session.values();
        let asked = shown.session.effects().iter().map(|effect| match effect {
            Effect::Emit { name, args } => {
                assert_eq!(values.string(*name).unwrap(), "asked");
                let Value::Int(size) = args[1] else { panic!() };
                (values.text(args[0]).unwrap().to_owned(), size)
            }
            _ => panic!(),
        });
        asked.collect()
    }
}

use std::{hint::black_box, time::Instant, io::{BufRead,Write}};
fn open(data: &[u8], count: i64) -> List<'_> {
    use loom_runtime::{binary::DecodeProfile, document::decode, model::SlotId};
    let doc = decode(data, DecodeProfile::Bundled).unwrap();
    let size = doc.slots.iter().position(|slot| doc.constants.string(slot.name) == Some("size")).unwrap() as u32;
    let surface = Surface { viewport: Size { width: 320., height: 150. }, ..Surface::default() };
    let page = Page::open_bytes(data, Trust::App, &[(SlotId(size), Input::Int(count))], &[], surface, &mut Host).unwrap();
    let shown = page.snapshot().unwrap();
    let scroll = (0..shown.session.instances().len())
        .find(|&i| shown.layout.element(i).is_some_and(|e| shown.layout.layout.n(e).kind == Kind::Scroll))
        .unwrap() as u32;
    List { page, surface, scroll }
}

fn main() {
    let count = std::env::args().nth(1).unwrap().parse::<i64>().unwrap();
    let mode = std::env::args().nth(2).unwrap();
    let n: usize = std::env::args().nth(3).unwrap().parse().unwrap();
    let hex = include_str!("../tests/fixtures/load-more.txt").trim();
    let data: Vec<u8> = (0..hex.len()).step_by(2).map(|i| u8::from_str_radix(&hex[i..i+2],16).unwrap()).collect();
    let data=match std::env::var("LOOM_MORE_CASE") {
        Ok(file)=>std::fs::read(file).unwrap(),
        Err(_)=>data,
    };
    let mut list = open(&data, count);
    assert!(list.asks(&[], 4.).is_empty());
    let step = |at: usize| if mode=="idle" {0.} else if mode=="travel" || mode=="long" {if at/8%2==0 {8.}else{-8.}} else if at%2==0 {1.} else {-1.};
    let run = |list:&mut List, at:usize| {assert!(black_box(list.asks(&[],step(at))).is_empty())};
    let window = |list:&List| {
        let v = list.page.snapshot().unwrap();
        let scroll=v.layout.element(list.scroll as usize).unwrap();
        let tree=&v.layout.layout.tree;
        let y=tree.offset(scroll).y;
        let height=tree.n(scroll).frame.height;
        let mut ids=Vec::new();
        for i in 0..v.session.instances().len() {
            if let Some(e)=v.layout.element(i) {
                let t=tree.n(e);
                if t.kind==Kind::Rect && t.frame.y+t.frame.height>y && t.frame.y<y+height {
                    ids.push(e);
                }
            }
        }
        (ids,y)
    };
    if mode=="show" {
        for j in 0..=4 {
            println!("{} {:?}",j,window(&list));
            run(&mut list,j)
        }
        return;
    }
    for i in 0..256 {run(&mut list,i)}
    if mode=="hold" {
        let mut line=String::with_capacity(16);
        let input=std::io::stdin();
        let mut input=input.lock();
        let mut pause=|k:usize| {
            println!("phase {k}");
            std::io::stdout().flush().unwrap();
            line.clear();
            assert!(input.read_line(&mut line).unwrap()>0)
        };
        pause(0);
        pause(1);
        for at in 0..n {run(&mut list,at)}
        pause(2);
        for at in 0..n {run(&mut list,at)}
        pause(3);
        black_box(list);
        return;
    }
    if mode=="proof" {
        let a=window(&list);
        run(&mut list,0);
        let b=window(&list);
        assert!(!a.0.is_empty() && a.0==b.0 && a.1+1.==b.1);
        run(&mut list,1);
        for i in 0..n {run(&mut list,i);assert_eq!(window(&list),if i%2==0 {b.clone()} else {a.clone()});}
        println!("verified {:?} {:?}",a,b);
        return;
    }
    let mut ns=Vec::with_capacity(n);
    let begin=Instant::now();
    for at in 0..n {
        let t=Instant::now();
        match mode.as_str() {
            "open" => {list=open(black_box(&data),count);},
            "trigger" => {
                let mut next=open(&data,count);
                let t=Instant::now();
                assert!(next.asks(&[],300000.).is_empty());
                assert_eq!(next.asks(&[],0.),[("list".to_owned(),count)]);
                assert!(next.asks(&[],0.).is_empty());
                ns.push(t.elapsed().as_nanos());
                continue
            }
            _ => run(&mut list,at)
        }
        ns.push(t.elapsed().as_nanos());
    }
    let elapsed=begin.elapsed().as_nanos();
    black_box(&list);
    ns.sort_unstable();
    println!("{count} {mode} {n} {} {} {} {} {}",ns[n/2],ns[n*95/100],ns[n*99/100],ns[n-1],elapsed/n as u128);
}
