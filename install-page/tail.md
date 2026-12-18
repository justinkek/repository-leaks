Each page carries the steps to update and to uninstall as well. The README in the folder above it holds every client it serves, in one place.

## Which version is installed

    claude plugin list

## Where the review runs

The review is a hook that runs before a shell command. A client that runs no hooks installs it and reviews nothing.

## What a removal leaves behind

Nothing: the uninstall steps remove the directory the plugin keeps to itself, `~/.repository-leaks`, along with the plugin.
