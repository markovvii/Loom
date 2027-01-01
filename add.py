from pathlib import Path
src=Path('rust/runtime/src/display/scene.rs')
keep=src.parent/'scene/keep.rs'
s=src.read_text()
a=s.index('    fn compose(&mut self, e: u32')
t=s[a:]
def one(t,x,y):
    assert t.count(x)==1,(x,t.count(x))
    return t.replace(x,y)
t=one(t, '            let (left, top) = (scope.clip.x - content[0], scope.clip.y - content[1]);', '''            if matches!(kind, Kind::Group | Kind::ForEach | Kind::ZStack) {
                let prior = into.last.seen.get(scene_seen as usize);
                eprintln!("element {} {:?} {:?} origin {:?} sides {:?} drawn {:?} view {:?} place {:?} prev {:?} kids {} name {}",e,kind,[own.x,own.y,own.width,own.height],scope.origin,sides,drawn,view,place,prior.map(|s|(s.element,s.view,s.place)),node.kids.count,name);
            }
            let (left, top) = (scope.clip.x - content[0], scope.clip.y - content[1]);'''.replace('node.kids.count','page.layout.tree.n(e).kids.count'))
t=one(t, '        let held = if scope.presenting() { self.held_headers(e) } else { None };', '''        if kind == Kind::ForEach {
            eprintln!("ForEach {} rows {} list {} clip {:?} offset {:?} viewport {:?} travel {}",e,rows,list,scope.clip,scope.origin,scope.pass.viewport,travel);
        }
        let held = if scope.presenting() { self.held_headers(e) } else { None };''')
src.write_text(s[:a]+t)
s=keep.read_text().replace('Clone, Copy, PartialEq)]\npub(super) enum Place','Clone, Copy, PartialEq, Debug)]\npub(super) enum Place')
keep.write_text(s)
