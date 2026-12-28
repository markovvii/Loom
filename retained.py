from pathlib import Path
src=Path("rust/runtime-proof/native/main.rs")
s=src.read_text().replace('let mut history = Default::default();','let mut kept: Option<Capture> = None;')
start=s.index('            let mut capture = Capture::open_on(')
end=s.index('            let mut unbound',start)
s=s[:start]+'''            if kept.is_none() {
                kept = Some(Capture::open_on(size.width as f32, size.height as f32, scale as f32, background)
                    .map_err(|e| format!("frame {step}: open: {e:?}"))?);
            }
            let capture = kept.as_mut().unwrap();
            let start = std::time::Instant::now();
'''+s[end:]
s=s.replace('let picture = match capture\n                .render_checkpoint(&mut history, scene.revision(), scene.frame())','''let built = start.elapsed().as_nanos();
            let mut forced = false;
            let picture = match capture
                .render(scene.revision(), scene.frame())''')
s=s.replace('None => capture.expose().map_err(|e| format!("expose: {e:?}"))?,','None => { forced = true; capture.expose().map_err(|e| format!("expose: {e:?}"))? },')
s=s.replace('let paint = loom_render::page_paint::PagePaint::new(snapshot.session);','''let total = start.elapsed().as_nanos();
            eprintln!("retained {step} {built} {total} {forced}");
            let paint = loom_render::page_paint::PagePaint::new(snapshot.session);''')
assert all(x in s for x in ('let built', 'let total', 'let capture = kept.', 'forced = true')) and 'history' not in s
src.write_text(s)
build=src.with_name('build.py')
s=build.read_text()
assert s.count('"--offline",')==1
build.write_text(s.replace('"--offline",','"--bin","loom-proof-pixels",'))
