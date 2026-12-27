#!/bin/zsh
# Clears this project's own leftovers. It takes no paths, so it can't be pointed at anything else.
#   scripts/clean.sh          list what would go
#   scripts/clean.sh --go     delete it
# Only things that are remade automatically: pretend camera cards, test folders, working copies, test results, build output.
# A folder of working copies goes only when every camera file in it is also in test_photos, by name and size.
# Never touched: the cards the on-screen tests use (they have names, not numbers), photos, Fuji's files, source code, git, and anything used in the last 2 hours.
set -eu
setopt null_glob
root=${0:A:h:h}
temp=${TMPDIR%/}
found=()
for item in $temp/heydarkroom-card-[0-9]* $temp/heydarkroom-test-* $temp/film-*-*-*-*-*; do
  [[ -z $(find $item -mmin -120 -print -quit) ]] && found+=($item)
done
for item in $root/.build/xcode-device $root/.build/probe; do [[ -d $item ]] && found+=($item); done      # rebuilt whenever they're needed

typeset -A have
for file in $root/test_photos/**/*(.N); do have[${${file:t}:l}/$(stat -f %z $file)]=1; done
for folder in $temp/heydarkroom-work/app_*(/N); do
  [[ -z $(find $folder -mmin -120 -print -quit) ]] || continue
  only=0
  for file in $folder/**/*(.N); do
    [[ $file == *-*.heic ]] || (( ${+have[${${file:t}:l}/$(stat -f %z $file)]} )) || only=1          # the app's own names have a dash
  done
  if (( only )); then print "Kept, holds a photo that is nowhere else here: ${folder:t}"; else found+=($folder); fi
done
for item in $root/.build/*.xcresult(/N); do [[ -z $(find $item -mmin -120 -print -quit) ]] && found+=($item); done

if (( ! $#found )); then print "Nothing to clean."; exit; fi
du -sch $found | if [[ ${1:-} == --go ]]; then tail -1; else cat; fi
if [[ ${1:-} == --go ]]; then rm -rf -- $found && print "Deleted."; else print "\nRun with --go to delete these."; fi
