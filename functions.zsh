# ----------------------------------------------------------------------
# ~/.dotfiles/functions.sh
# Mark Spain
# ----------------------------------------------------------------------

# get operating system
# --------------------------------------
OS=$(uname)

# qfind - used to quickly find files that contain a string in a directory
# --------------------------------------
qfind() {
  if [[ -z $1 ]] || [[ $1 == "--help" ]] || [[ $1 == "-h" ]]; then
    echo "qfind - used to quickly find files that contain a string in a directory"
    echo "Usage: qfind DIRECTORY STRING"
    echo "  or:  qfind STRING"
    echo ""
    echo "Searches for files containing STRING recursively from DIRECTORY,"
    echo "  or the current directory if  DIRECOTRY is omitted"
    return 0
  fi
  dir=$1
  str=$2
  if [[ -z $2 ]]; then
    dir=.
    str=$1
  fi
  find $dir -type f -print0 | xargs -0 grep -l $str;
}

# loop - run 1 or more commands in a loop with a specified sleep duration
# --------------------------------------
loop() {
  if [[ -z $1 ]] || [[ -z $2 ]]; then
    echo "loop - run 1 or more commands in a loop with a specfied sleep duration"
    echo "USAGE: loop \"COMMAND\" \"SLEEP_DURATION\""
    echo ""
    echo "Runs the COMMAND (include double quotes) indefinitely every SLEEP_DURATION seconds"
    return 0;
  fi
  COMMAND=$1
  SLEEP_DURATION=$2
  while true; do eval $COMMAND; sleep $SLEEP_DURATION; done
}

# ff - search current directory for specified pattern
# --------------------------------------
unalias ff 2>/dev/null
ff() {
  fd $1 .
}

# psgrep - search for the specified process
# --------------------------------------
psgrep() {
  input=$1
  out=$(ps aux | grep -i --color=always "$input" | grep -v 'grep')
  [[ -z "$out" ]] && out="No process named $input found."
  echo $out
}

# clearfile - clear the contents of a specified file
# --------------------------------------
clearfile() {
  echo -n > $1
}

# weather - prints the day's weather forcast using wttr.in
# --------------------------------------
weather() {
  # if current number of terminal columns is greater or equal to 126
  if [[ $(tput cols) -ge 126 ]]; then
    # motd script version (long) (>= 126 cols)
    curl -m 10 "https://wttr.in/${WEATHER_LOCATION:-}?u1qF"
  else
    # motd script version (short)
    curl -m 10 "https://wttr.in/${WEATHER_LOCATION:-}?u1qFn"
  fi
}

# print out the current terminal colors
# --------------------------------------
palette() {
  for i in {0..255}; do
    print -Pn "%K{$i}  %k%F{$i}${(l:3::0:)i}%f " ${${(M)$((i%6)):#3}:+$'\n'};
  done
}

# print the escape sequence for the color code
# --------------------------------------
printc() {
  local color="%F{$1}"
  echo -E ${(qqqq)${(%)color}}
}

# updatea_fzf_git - updates fzf-git.sh by pulling the latest and sourcing the file
# --------------------------------------
update_fzf_git() {
  current_dir=$(pwd)
  cd $HOME/.fzf-git.sh
  git pull
  source $HOME/.fzf-git.sh/fzf-git.sh
  cd $current_dir
}

# dotfiles - update managed repos, packages and release tools
# --------------------------------------
dotfiles() {
  case "${1:-help}" in
    update)
      shift
      bash "$HOME/.dotfiles/scripts/update.sh" "$@"
      ;;
    *) print -r -- 'Usage: dotfiles update [--dry-run]'
       print -r -- '       dotfiles help' ;;
  esac
}
