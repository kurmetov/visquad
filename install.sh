#!/bin/sh
# visquad: Claude Code and Antigravity agents in tmux. Installs visquad to ~/.local/bin, its two skills, the
# revive unit for systemd (if present), hooks in ~/.claude/settings.json and ~/.gemini/config/hooks.json.
# Re-running duplicates nothing: this is also how you update visquad.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
bin=$HOME/.local/bin settings=$HOME/.claude/settings.json agy_hooks=$HOME/.gemini/config/hooks.json
mkdir -p "$bin" "$(dirname "$settings")" "$(dirname "$agy_hooks")"
# new inode: running copies of visquad keep reading the old file
install -m 755 "$here/visquad" "$bin/visquad.new" && mv -f "$bin/visquad.new" "$bin/visquad"
for name in visquad visquad-board; do
  install -D -m 644 "$here/skills/$name/SKILL.md" "$HOME/.claude/skills/$name/SKILL.md"
  if [ -d "$HOME/.gemini" ]; then install -D -m 644 "$here/skills/$name/SKILL.md" "$HOME/.gemini/antigravity/skills/$name/SKILL.md"; fi
done
unit=
if command -v systemctl >/dev/null 2>&1 && systemctl --user show-environment >/dev/null 2>&1; then
  unit=$HOME/.config/systemd/user; mkdir -p "$unit"
  # the unit gets this shell's PATH: claude/agy installed by npm, nvm, ~/.bun... are found after a reboot too
  path=$PATH; case ":$path:" in *":$bin:"*) ;; *) path=$bin:$path ;; esac
  while IFS= read -r l; do
    case $l in Environment=PATH=*) l="Environment=PATH=$(printf '%s' "$path" | sed 's/%/%%/g')" ;; esac
    printf '%s\n' "$l"
  done < "$here/visquad-revive.service" > "$unit/visquad-revive.service"
  chmod 644 "$unit/visquad-revive.service"
  systemctl --user daemon-reload && systemctl --user enable --quiet visquad-revive.service
fi
[ -f "$settings" ] || echo '{}' > "$settings"
tmp=$(mktemp "$settings.XXXXXX")
# shellcheck disable=SC2016  # $HOME is expanded by the hook's shell, not here
jq --arg tp '$HOME/.local/bin/visquad' '
  def hook($ev; $arg; $t): "\($tp) hook \($arg)" as $c
    | if any(.hooks[$ev][]?.hooks[]?; .command == $c) then . else .hooks[$ev] += [{hooks: [{type: "command", command: $c, timeout: $t}]}] end;
  hook("Stop"; "stop"; 30) | hook("UserPromptSubmit"; "work"; 10) | hook("Notification"; "wait"; 10) | hook("SessionEnd"; "end"; 10)' \
  "$settings" > "$tmp" && mv "$tmp" "$settings"
[ -f "$agy_hooks" ] || echo '{}' > "$agy_hooks"
tmp=$(mktemp "$agy_hooks.XXXXXX")
# shellcheck disable=SC2016
jq --arg tp '$HOME/.local/bin/visquad' '
  .visquad = {
    SessionStart: [{type: "command", command: "\($tp) hook agy-start", timeout: 10}],
    PreInvocation: [{type: "command", command: "\($tp) hook agy-work", timeout: 10}],
    Stop: [{type: "command", command: "\($tp) hook agy-stop", timeout: 30}]
  }' "$agy_hooks" > "$tmp" && mv "$tmp" "$agy_hooks"
echo "visquad: $bin/visquad, skills visquad visquad-board, ${unit:+revive unit enabled, }hooks for Claude ($settings) and Antigravity ($agy_hooks)"
