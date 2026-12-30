"""Chaque texte français du code doit avoir sa traduction anglaise, une seule fois."""
import pathlib, re, subprocess, json, sys

app = pathlib.Path(__file__).resolve().parent.parent / "app"
strings = app / "en.lproj/Localizable.strings"
subprocess.run(["plutil", "-lint", "-s", str(strings)], check=True)
keys = re.findall(r'^"((?:[^"\\]|\\.)*)"\s*=', strings.read_text(), re.M)
problems = [f"en double : {k}" for k in sorted({k for k in keys if keys.count(k) > 1})]


def literal(text, start):
    """Texte entre guillemets, chaque \\(valeur) remplacée par ◊ (parenthèses et guillemets imbriqués compris)."""
    out, i = "", start
    while text[i] != '"':
        if text.startswith("\\(", i):
            depth, i, quoted = 1, i + 2, False
            while depth:
                c = text[i]
                if c == '"': quoted = not quoted
                elif not quoted: depth += (c == "(") - (c == ")")
                i += 1
            out += "◊"
        elif text[i] == "\\":
            out += text[i:i + 2]; i += 2
        else:
            out += text[i]; i += 1
    return out


def plain(key):
    return re.sub(r"%(\d+\$)?(lld|@|d|f|\.\d+f|ld)", "◊", key).replace("%%", "%")


known = {plain(k) for k in keys}
count = 0
for source in sorted(app.glob("*.swift")):
    text = source.read_text()
    for match in re.finditer(r'(?:String\(localized: |\b(?:Text|Button|Label|Toggle|Menu|Picker|Section)\(|\.help\()"', text):
        key = literal(text, match.end())
        # Sans lettres hors des valeurs, ou sigle : rien à traduire
        if not re.search(r"[^\W\d_]{2}", key.replace("◊", "").replace("IP", "")): continue
        count += 1
        if key not in known and "verbatim" not in match.group():
            problems.append(f"sans traduction : {source.name}:{text.count(chr(10), 0, match.start()) + 1} {key}")
    # Text(condition ? "un texte" : "un autre") : les deux textes, quand ils sont simples
    for match in re.finditer(r'\b(?:Text|Button|Label|Toggle)\([^"\n]*\? "((?:[^"\\]|\\.)*)" : "((?:[^"\\]|\\.)*)"', text):
        for key in match.groups():
            if "verbatim" in match.group() or "\\(" in key or not re.search(r"[^\W\d_]{2}", key): continue
            count += 1
            if key not in known:
                problems.append(f"sans traduction : {source.name}:{text.count(chr(10), 0, match.start()) + 1} {key}")
print("\n".join(problems) or f"  ok     {count} textes traduits")
sys.exit(bool(problems))
