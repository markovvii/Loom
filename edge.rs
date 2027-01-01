
fn qa28_group_walk(case: &str) {
    use crate::display::KeptCommands;
    use crate::layout::tree::NIL;
    use super::Place;
    let folder = std::path::PathBuf::from(std::env::var("QA_CASES").unwrap());
    let bytes = std::fs::read(folder.join(case)).unwrap();
    // Changing only height holds the top edge. A simultaneous inverse
    // change in offset and height holds the bottom. Include both reversals.
    let schedule: &[(f64, f64, Option<i64>)] = &[
        (0.,210.,None), (52.,210.,None), (0.,202.,None), (0.,210.,None),
        (0.,198.,Some(1)), (0.,210.,None), (0.,198.,Some(-1)), (0.,210.,None),
        (8.,202.,None), (-8.,210.,None), (8.,202.,Some(6)), (-8.,210.,None),
        (8.,202.,Some(-1)), (-8.,210.,None), (0.25,210.,None), (0.,187.25,None),
        (0.,210.,None), (-0.25,210.,None), (1.25,208.75,None), (-1.25,210.,None),
        (84.,210.,None), (0.,202.,Some(3)), (0.,210.,None), (0.,202.,Some(-1)),
        (0.,210.,None), (-42.,210.,None), (0.,202.,None), (0.,210.,None),
        (0.1,210.,None), (0.9,209.,None), (-1.,210.,None), (-94.,210.,None),
    ];
    for density in [1.0,1.25,1.5,2.0] {
        let (mut kept,mut fresh) = (Shown::open(&bytes,false),Shown::open(&bytes,true));
        let mut last = (0_u64, Vec::<Command>::new());
        let (mut total,mut reused,mut ranges_count,mut groups) = (0,0,0,0);
        let (mut top,mut bottom,mut nested,mut events,mut masks,mut turns,mut animated)=(0,0,0,0,0,0,0);
        for (tick,&(dy,h,selected)) in schedule.iter().enumerate() {
            let label = format!("{case} density={density} tick={tick} dy={dy} height={h}");
            for shown in [&mut kept,&mut fresh] {
                shown.size = Size {width:312.,height:h};
                shown.grid = Grid {factor:1.,backing:density};
                if let Some(id) = selected {
                    shown.session.step(&[Event::Handler("select",&[Input::Int(id as _)])]).unwrap();
                }
                if dy != 0. { shown.wheel(dy); }
                shown.draw(tick as f64 * 0.067);
            }
            if selected.is_some() { events+=1; }
            let scene=&kept.scene;
            assert_eq!(fresh.scene.kept_commands(),0,"{label}");
            assert_scenes_match(scene,&fresh.scene,&label);
            assert_eq!(scene.focused_field_seen,fresh.scene.focused_field_seen,"{label}");
            if tick==0 {
                assert!(fresh.scene.visited.iter().any(|&e| fresh.page.layout.n(e).kind==Kind::Scroll));
                assert!(!fresh.scene.visited.iter().any(|&e| fresh.page.layout.n(e).kind==Kind::List));
            }
            for &e in &fresh.scene.visited {
                let tree=&fresh.page.layout;
                if tree.n(e).kind==Kind::Group {
                    let mut p=tree.n(e).parent;
                    while p!=NIL {
                        if tree.n(p).kind==Kind::Group {nested+=1;break;}
                        p=tree.n(p).parent;
                    }
                }
            }
            for c in &scene.commands {
                match c.step {
                    Step::Group{effect:Effect::Mask{..},..} => masks+=1,
                    Step::Group{effect:Effect::Transform(t),..} if t.b.abs()+t.c.abs()>1e-8 => turns+=1,
                    _ => {}
                }
            }
            animated+=scene.loops.len()+usize::from(scene.wake.is_some());
            let ranges=scene.kept_since(last.0);
            let mut used=vec![false;last.1.len()];
            let mut map=vec![None;scene.commands.len()];
            let mut end=0;
            let mut n=0;
            for r in ranges {
                assert!(r.count>0 && r.first>=end,"overlap in new frame {r:?} {label}");
                end=r.first.checked_add(r.count).unwrap();
                assert!(end as usize<=scene.commands.len(),"{r:?} {label}");
                assert!(r.before.checked_add(r.count).unwrap() as usize<=last.1.len(),"{r:?} {label}");
                for i in 0..r.count {
                    let (a,b)=((r.first+i) as usize,(r.before+i) as usize);
                    assert!(!std::mem::replace(&mut used[b],true),"overlap in old frame {r:?} {label}");
                    assert!(map[a].replace(b as u32).is_none());
                    let (new,old)=(scene.commands[a],last.1[b]);
                    assert_eq!(new.element,old.element,"{label}");
                    assert_eq!(std::mem::discriminant(&new.step),std::mem::discriminant(&old.step),"{label}");
                    n+=1;
                }
            }
            let mut lookup=KeptCommands::new(ranges);
            for (at,before) in map.into_iter().enumerate() {
                assert_eq!(lookup.before(at as u32),before,"lookup {label}");
            }
            assert_eq!(lookup.before(scene.commands.len() as u32),None,"past end {label}");
            assert!(n<=scene.kept_commands() && !scene.commands.is_empty(),"{label}");
            assert!(scene.kept_since(scene.turn().wrapping_sub(2)).is_empty());
            if scene.turn()!=last.0 {
                for entry in &scene.seen {
                    if kept.page.layout.n(entry.element).kind!=Kind::Group || scene.visited.contains(&entry.element)
                        || entry.cmd_first==entry.cmd_end {continue;}
                    groups+=1;
                    if let Some(prev)=scene.last.seen.iter().find(|p|p.element==entry.element)
                        && prev.place[1]==Place::Across && entry.place[1]==Place::Across
                        && (prev.view[1]!=entry.view[1] || prev.view[3]!=entry.view[3]) {
                        assert!(ranges.iter().any(|r| r.first==entry.cmd_first && r.before==prev.cmd_first
                            && r.count==entry.cmd_end-entry.cmd_first),"{label}");
                        assert_eq!(prev.turn_first,prev.turn_end,"rotated group {label}");
                        if prev.view[1]==entry.view[1] { top+=1; }
                        else if prev.view[3]==entry.view[3] { bottom+=1; }
                        else {panic!("both edges changed {label}");}
                    }
                }
            }
            ranges_count+=ranges.len();
            total+=scene.commands.len();
            reused+=n;
            last=(scene.turn(),scene.commands.clone());
        }
        println!("RESULT {case} scale={density} frames={} events={events} commands={total} reused={reused} ranges={ranges_count} groups={groups} top={top} bottom={bottom} nested={nested} masks={masks} turns={turns} animated={animated}",schedule.len());
        assert!(nested>0 && events>0,"nested groups required in {case}");
    }
}
#[test]
fn qa28_group_edges_long() {qa28_group_walk("long");}
#[test]
fn qa28_group_edges_mask() {qa28_group_walk("mask");}
#[test]
fn qa28_group_edges_turn() {qa28_group_walk("turn");}
#[test]
fn qa28_group_edges_motion() {qa28_group_walk("motion");}
