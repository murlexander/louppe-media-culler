# Source it (zsh). Compiles a Swift helper once per version of its source, outside
# iCloud, and prints the path of the program.
swift_tool() {
    local source="$1" name="${1:t:r}" folder temporary
    folder="/private/tmp/louppe-tools-$(shasum -a 256 "$source" | awk '{print $1}')"
    if [[ ! -x "$folder/$name" ]]; then
        mkdir -p "$folder"
        temporary="$(mktemp "$folder/$name.XXXXXX")" || return 1
        if ! xcrun swiftc "$source" -o "$temporary" >&2; then rm -f "$temporary"; return 1; fi
        mv -f "$temporary" "$folder/$name"
    fi
    print -r -- "$folder/$name"
}
