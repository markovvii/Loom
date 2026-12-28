from pathlib import Path
import subprocess
target = Path("rust/runtime/src/layout/load_more.rs")
baseline = target.read_text()
subprocess.run(["git", "apply", "--index", "../checks/indexed.patch"], check=True)
subprocess.run(["git", "diff", "--cached", "--check"], check=True)
after = target.read_text()
prefix='    pub(crate) fn track_more_requests('
postfix='\n}\n\nimpl Session'
def parts(source):
    start=source.index(prefix)
    end=source.index(postfix,start)
    return source[:start],source[start:end],source[end:]
header, before, tail = parts(baseline)
begin, indexed, footer = parts(after)
assert (begin,footer)==(header,tail)
selector=before.split(' {\n',1)[0]+""" {
        static INDEXED: std::sync::OnceLock<bool> = std::sync::OnceLock::new();
        if *INDEXED.get_or_init(|| std::env::var("LOOM_FLOW").unwrap() == "after") {
            self.measure_after(session)
        } else {
            self.measure_before(session)
        }
    }

"""
def method(source, name):
    return '    #[inline(never)]\n'+source.replace('pub(crate) fn track_more_requests', 'fn measure_'+name,1)
target.write_text(header+selector+method(before,'before')+'\n\n'+method(indexed,'after')+tail)
