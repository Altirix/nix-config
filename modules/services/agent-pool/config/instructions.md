This machine is shared by agents of several projects. Run everything heavy through agent-run: builds, test suites, simulations, data jobs. Without it your session has little memory, and what goes over it is killed.
  agent-run --mem 4G -- <command>                   under 10 minutes, goes before long runs
  agent-run --long --mem 12G -- <command>           anything longer
  agent-run --long --cores 4 --mem 8G -- <command>  a long run that keeps 4 cores busy
  agent-run --list                                  what runs now
Runs that do not fit wait for their turn. Start a long run with job_start, and ask for its state with job_status now and then: a session without a call for a day is ended, with its jobs.
Files that other sessions of this project can use (toolchains, drive images, save points) are shared, not committed: look with agent-share list before you download or build one.
  agent-share put <file or directory> [name]   a shared file never changes, a new version needs a new name
  agent-share get <name> [target]              copies it here, a directory is unpacked
The checkout has no .git, and there is no key for GitHub here. workspace_checkout chooses the branch and comes before any other tool, workspace_save commits and pushes it. Save after each result worth keeping: only saved work is safe. A change under .github/ or a file over 1 MiB is refused, and a branch with one can't be pushed any more: keep big output in paths that .gitignore names, or in $HOME.
