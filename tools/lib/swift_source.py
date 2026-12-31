import re


SLEEP = re.compile(r"\b(?:Task(?:\s*<[^>\n]+>)?|(?:Continuous|Suspending)Clock(?:\(\))?|clock)\s*\.\s*sleep\s*\(")


def code_lines(lines: list[str], *, comments: dict[int, str] | None = None) -> list[str]:
    """Strip comments and strings, optionally recording each commented line by index."""
    out: list[str] = []
    in_block = 0          # /* */ nesting depth
    in_multiline_str = False  # inside a """ ... """ literal
    for raw in lines:
        start = 0 if in_block else None
        buf: list[str] = []
        i, n = 0, len(raw)
        while i < n:
            two = raw[i:i + 2]
            three = raw[i:i + 3]
            if in_multiline_str:
                if three == '"""':
                    in_multiline_str = False
                    i += 3
                else:
                    i += 1
                continue
            if in_block:
                if two == "*/":
                    in_block -= 1
                    i += 2
                elif two == "/*":
                    in_block += 1
                    i += 2
                else:
                    i += 1
                continue
            # Not currently inside a block comment or multiline string.
            if three == '"""':
                in_multiline_str = True
                i += 3
                continue
            if two == "/*":
                if start is None:
                    start = i
                in_block += 1
                i += 2
                continue
            if two == "//":
                if start is None:
                    start = i
                break  # rest of line is a comment
            if raw[i] == '"':
                # Skip a single-line string literal (handles \" escapes).
                i += 1
                while i < n and raw[i] != '"':
                    if raw[i] == "\\":
                        i += 2
                    else:
                        i += 1
                i += 1
                continue
            buf.append(raw[i])
            i += 1
        if comments is not None and start is not None:
            comments[len(out)] = raw[start:]
        out.append("".join(buf))
    return out
