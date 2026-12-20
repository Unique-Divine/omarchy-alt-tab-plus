#!/bin/bash
# Live smoke test with the plugin enabled and the switcher idle.
set -eu
panel() { omarchy-shell io.github.unique-divine.alt-tab-plus "$@"; }
[[ $(panel state) == closed ]]
trap 'panel hide >/dev/null' EXIT
show() {
  panel show "$1" >/dev/null
  sleep .2
  [[ $(panel state) == "$2" ]]
}
# A window can disappear between snapshot and display.
valid='{"windows":["0xdead"],"columns":1,"index":0,"filter":"","offset":0,"matches":1,"total":1}'
show "$valid" open
show '{' closed
show "${valid/0xdead/invalid}" closed
show "${valid/0xdead/0x123456789abcdef01}" closed
show "$valid$(printf '%16384s' ' ')" closed
show "${valid/\"index\":0/\"index\":1}" closed
show "${valid/\"0xdead\"/$(printf '"0x1",%.0s' {1..256})\"0x2\"}" closed
show "$valid" open
