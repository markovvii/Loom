from pathlib import Path
p=Path("Tests/LoomTests/HostedMotionPlanTests.swift")
s=p.read_text()
a="        func fields(_ list: [(String, [UInt8])]) -> [UInt8] { [7] + count(list.count) + list.flatMap { count($0.0.utf8.count) + Array($0.0.utf8) + $0.1 } }"
b="""        func fields(_ list: [(String, [UInt8])]) -> [UInt8] {
            var out: [UInt8] = [7]
            out += count(list.count)
            for (field, body) in list {
                out += count(field.utf8.count)
                out += Array(field.utf8)
                out += body
            }
            return out
        }"""
assert s.count(a)==1
p.write_text(s.replace(a,b))
