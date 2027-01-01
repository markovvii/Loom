from pathlib import Path
src=Path('rust/runtime/src/display/scene.rs')
keep=src.parent/'scene/keep.rs'
s=src.read_text()
a=s.index('    fn compose(&mut self, e: u32')
t=s[a:]
def one(t,x,y):
    assert t.count(x)==1,(x,t.count(x))
    return t.replace(x,y)
t=one(t,"        if kind == Kind::Spinner {\n            into.breaks += 1;\n            into.last_spinner = into.breaks;",'''        eprintln!("visit {:?} {:?}", kind, node.kids.count);
        if kind == Kind::Spinner {
            into.breaks += 1;
            into.last_spinner = into.breaks;''')
t=one(t, '            page.reaches[e as usize].scene_seen = index;\n                return;', '''            page.reaches[e as usize].scene_seen = index;
                eprintln!("hit {:?} {:?}",kind,place);
                return;''')
t=one(t,'                tracked = Some((into.snapshot_mark(&page.movers), content, view, place, row || child));','''                eprintln!("mark {:?} {:?} row={} child={}",kind,place,row,child);
                tracked = Some((into.snapshot_mark(&page.movers), content, view, place, row || child));''')
t=one(t,"        self.compose_body(e, kind, own, leaf, name, scope, into);",'''        if kind.transparent() && !leaf {
            let kids = self.layout.tree.children(e);
            eprintln!("transparent {:?} {} {:?} wrapped={} pinned={} chosen={} tabs={} shifts={} list={} layers={}",kind,kids.len(),self.layout.tree.n(kids[0]).kind,self.only_wraps(e,kind),scope.pinned().len(),scope.chosen().is_some(),self.tabs.element().is_some(),self.entrances.affects_reach(e),self.row_drag.is_some(),self.is_layered(e));
        }
        eprintln!("body {:?}",kind);
        self.compose_body(e, kind, own, leaf, name, scope, into);''')
for func,label in [('    fn compose_layer_slow(','slow'),('    fn show_children(','children')]:
    i=t.index('\n',t.index(func))
    t=t[:i]+'\n        eprintln!("'+label+' {:?}",self.layout.tree.n(e).kind);'+t[i:]
src.write_text(s[:a]+t)
s=keep.read_text().replace('Clone, Copy, PartialEq)]\npub(super) enum Place','Clone, Copy, PartialEq, Debug)]\npub(super) enum Place')
s=one(s,'    if !fits_x || !fits_y { return None; }','''    if !fits_x || !fits_y {
        eprintln!("miss {:?} {:?} {:?} was {:?} {:?} moved {} {}",page.layout.tree.n(e).kind,place[0],place[1],seen.place[0],seen.place[1],dx!=0.,dy!=0.);
        return None;
    }''')
keep.write_text(s)
