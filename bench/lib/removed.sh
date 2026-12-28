# Sourced by the gates that ask for a switch or a target the self-hosted compiler no longer has. IYI is the compiler asked.
#
#   not_asked LABEL ARGUMENT...   0, with a line that says so, when a build with these arguments is refused as removed in 0.23.0
#
# The compiler's own sentence decides, so hosted is asked as it was, and a switch that is refused for another reason still fails
# in the step that needs it.
not_asked() {
  local label="$1" dir gone=1
  shift
  dir="$(mktemp -d)" || return 1
  echo 'puts 1' > "$dir/gone.iyi"
  (cd "$dir" && "$IYI" build --no-color "$@" -o gone gone.iyi) > "$dir/log" 2>&1 ||
    ! grep -qE 'was removed in 0\.23\.0|iyi 0\.22\.0 is the last release that builds for' "$dir/log" || gone=0
  rm -rf "$dir"
  [ "$gone" -eq 0 ] && echo "  $label: not asked: removed in 0.23.0"
  return "$gone"
}
