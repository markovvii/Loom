import pathlib
import re
import sys

for name in sys.argv[1:]:
    file = pathlib.Path(name)
    text = file.read_text()
    said = 'eprintln!("refused at {}:{}", file!(), line!()); '
    text = text.replace("return Err(Error::Effect)", "return { " + said + "Err(Error::Effect) }")
    text = text.replace("if visible { Err(Error::Effect) }", "if visible { " + said + "Err(Error::Effect) }")
    text = text.replace(".reads_below { Err(Error::Effect) }", ".reads_below { " + said + "Err(Error::Effect) }")
    text = text.replace(".ok_or(Error::Effect)", ".ok_or_else(|| { " + said + "Error::Effect })")
    file.write_text(text)
    print(name, text.count("refused at"))
