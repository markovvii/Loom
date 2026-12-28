from pathlib import Path
src = Path("rust/runtime-proof/project.rs")
body = src.read_text()
needle = '                    self.record(3, display_rows::difference(&want.access, &access));'
probe = r'''
                    {
                        use std::io::Write;
                        let mut out = std::io::BufWriter::new(std::io::stderr().lock());
                        out.write_all(b"LOOM-VIS-1").unwrap();
                        out.write_all(&(self.index as u64).to_le_bytes()).unwrap();
                        for rows in [&got, &paint, &access] {
                            out.write_all(&(rows.len() as u64).to_le_bytes()).unwrap();
                            for row in rows {
                                for part in row {
                                    out.write_all(&(part.len() as u64).to_le_bytes()).unwrap();
                                    out.write_all(part.as_bytes()).unwrap();
                                }
                            }
                        }
                        out.flush().unwrap();
                    }'''
assert body.count(needle) == 1
body = body.replace(needle, needle + probe)
src.write_text(body)
p = Path("rust/runtime-proof/replay.py")
body = p.read_text()
target = '''        checked = subprocess.run([rust, result["bundle"], "project", directory / "hosts"],
                                 stdin=stream, capture_output=True, timeout=240, env=env)'''
assert body.count(target) == 1
body = body.replace(target, '''        import hashlib
        with tempfile.TemporaryFile(dir=directory) as raw:
            checked = subprocess.run([rust, result["bundle"], "project", directory / "hosts"],
                                     stdin=stream, stdout=subprocess.PIPE, stderr=raw, timeout=240, env=env)
            raw.seek(0)
            h = hashlib.sha256()
            count = 0
            remain = b""
            tag = b"LOOM-VIS-1"
            for part in iter(lambda: raw.read(1024 * 1024), b""):
                h.update(part)
                count += (remain + part).count(tag)
                remain = part[-(len(tag)-1):]
            result["raw"] = [raw.tell(), count, h.hexdigest()]
            raw.seek(max(0, raw.tell()-300))
            checked.stderr = raw.read()''')
compile(body, 'replay.py', 'exec')
p.write_text(body)
