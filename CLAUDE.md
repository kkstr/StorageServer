# StorageServer

The home's shared drive for photos and files: container 112, `nas`, on `pve`. k asked for this repository on 2026-12-25. `README.md` has everything.

- **It holds k's real files, and there is no second copy.** Never delete, move or open them. Test only with `test.sh`, which stays in a folder of its own.
- Change the container only through `create.sh`, so that it can be made again. Before that, run `bash test/create.sh`, which uses stand-ins. Then run it on `pve` with `--apply`, and `test.sh` after it.
- The 4 TB disk (`bulk`) came with k's files on it. Never format, repair or tidy it.
- `create.sh` must never delete, shrink or replace anything that holds files, and must be safe to run twice.
- CAD files don't belong on it. They stay in PDMLite.
- This repository is public. Never put in: passwords, names of files on the drive, the public address, or the name of any company.
- After a change to its address, size or place, update ServerDocumentation in the same sitting.
