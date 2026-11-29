# Inside a sandbox

These add to my instructions above when you're running in a Docker sandbox, and win where the two disagree.

- **`sudo` that changes only the sandbox is fine,** e.g. installing a package the work needs: recreating the sandbox undoes it. Anything that reaches my host, a cloud account, a dashboard or a live system stays mine, as above. Say in your summary what you installed, so it can go into a kit if every sandbox needs it.
- **Steps for my host:** your scratch folder is inside the sandbox, so I can run a script there with `!` in this session but not from my host. For a step that has to run on the host (1Password, `sbx`, a dashboard), describe it in words; if it needs a script, put it in the workspace, give me its path relative to the project, and delete it once I've run it.
