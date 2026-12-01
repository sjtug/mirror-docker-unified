import dataclasses as dc

INDENT = "\t"


def set_indent(width: int | None = None):
    global INDENT
    INDENT = "\t" if width is None else " " * width


@dc.dataclass
class Node:
    name: str = ""
    children: list["Node"] = dc.field(default_factory=list)
    comment: str = ""

    def __str__(self, level: int = 0):
        if self.name == "" and len(self.children) == 0:
            return ""
        elif self.name == "":
            return "\n\n".join([child.__str__(level=level) for child in self.children])
        elif len(self.children) == 0:
            lines = self.name.split("\n")
            return (
                "\n".join([INDENT * level + line if line else "" for line in lines])
                + self.comment_str()
            )
        else:
            children_str = "\n".join(
                [child.__str__(level=level + 1) for child in self.children]
            ).rstrip("\n")
            block_name = "" if self.name.isspace() else f"{self.name} "
            return (
                INDENT * level
                + block_name
                + "{"
                + self.comment_str()
                + "\n"
                + children_str
                + "\n"
                + INDENT * level
                + "}"
            )

    def comment_str(self):
        return "" if len(self.comment) == 0 else f" # {self.comment}"


BLANK_NODE = Node()


def node_from_spec(
    item: str | dict,
    substitutions: dict[str, str] | None = None,
) -> Node:
    """Deserialize a JSON AST entry (string leaf or `{name, children, comment}`) into a Node."""
    subs = substitutions or {}

    def apply_subs(value: str) -> str:
        for key, replacement in subs.items():
            value = value.replace(key, replacement)
        return value

    if isinstance(item, str):
        return Node(apply_subs(item))
    return Node(
        apply_subs(item.get("name", "")),
        [node_from_spec(child, subs) for child in item.get("children", [])],
        apply_subs(item.get("comment", "")),
    )
