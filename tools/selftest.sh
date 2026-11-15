#!/bin/zsh
# Runs the in-app self-test against a fresh temporary data folder. Exit code 0 when every check passed.
set -u
rm -rf ~/Library/Saved\ Application\ State/com.forgedeck.app.savedState
home=/tmp/ForgeDeck-selftest-home
rm -rf $home
FORGEDECK_HOME=$home ~/Applications/ForgeDeck.app/Contents/MacOS/ForgeDeck --selftest
