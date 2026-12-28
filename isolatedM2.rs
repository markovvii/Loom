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

    use loom_runtime::{binary::DecodeProfile, document::decode, model::SlotId};
    let size={
        let doc = decode(&data, DecodeProfile::Bundled).unwrap();
        doc.slots.iter().position(|slot| doc.constants.string(slot.name) == Some("size")).unwrap() as u32
    };
    let surface = Surface { viewport: Size { width: 320., height: 150. }, ..Surface::default() };
    let mut ns=Vec::with_capacity(n);
    let mut list=open(&data,count);
    if mode=="inner" { assert!(list.asks(&[],4.).is_empty()); }
    let opening=||Page::open_bytes(black_box(&data),Trust::App,&[(SlotId(size),Input::Int(count))],&[],surface,&mut Host).unwrap();
    let mut total=0;
    for i in 0..n+128 {
        let start = Instant::now();
        let delta=match mode.as_str() {
            "show" => {
                let page = opening();
                let t=start.elapsed().as_nanos();
                black_box(&page);
                t
            }
            "open" => {
                list=open(&data,count);
                start.elapsed().as_nanos()
            }
            "rebuild" => {
                let next=open(&data,count);
                let t=start.elapsed().as_nanos();
                list=next;
                t
            }
            "release" => {
                let next=open(&data,count);
                let old=std::mem::replace(&mut list,next);
                let at=Instant::now();
                drop(old);
                at.elapsed().as_nanos()
            }
            "trigger" | "land" | "deliver" | "settle" => {
                let mut next = open(&data,count);
                let from = Instant::now();
                assert!(next.asks(&[],300000.).is_empty());
                let ask = Instant::now();
                assert_eq!(next.asks(&[],0.),[("list".to_owned(),count)]);
                let shown = Instant::now();
                assert!(next.asks(&[],0.).is_empty());
                let end = Instant::now();
                match mode.as_str() {
                    "trigger" => end.duration_since(from),
                    "land" => ask.duration_since(from),
                    "deliver" => shown.duration_since(ask),
                    _ => end.duration_since(shown)
                }.as_nanos()
            }
            "state" => {
                let mut next = open(&data,count);
                assert!(next.asks(&[],300000.).is_empty());
                assert_eq!(next.asks(&[],0.),[("list".to_owned(),count)]);
                let at=Instant::now();
                let asks=next.asks(&[Event::Handler("arrive", &[Input::Int(40)])],0.);
                let t=at.elapsed().as_nanos();
                assert!(asks.is_empty());
                assert!(next.asks(&[],0.).is_empty());
                assert!(next.asks(&[],30000.).is_empty());
                assert_eq!(next.asks(&[],0.),[("list".to_owned(),count+40)]);
                t
            }
            "steady" | "inner" => {
                assert!(list.asks(&[],if i%2==0{1.}else{-1.}).is_empty());
                start.elapsed().as_nanos()
            }
            _=>panic!()
        };
        if i>=128 { ns.push(delta);total+=delta; }
    }
    black_box(&list);
    ns.sort_unstable();
    println!("{count} {mode} {n} {} {} {} {} {}",ns[n/2],ns[n*95/100],ns[n*99/100],ns[n-1],total/n as u128);
}
