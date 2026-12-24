"""Move one legacy backup without replacing the destination or copying bytes."""

import ctypes
import os
import stat
import sys
from pathlib import Path


def recover_backup(root, stash, name):
    if stash not in {"startup_dock_side_backup_suite_stash", "backup_prune_isolation_suite_stash"}:
        raise ValueError("unexpected backup directory")
    if not name:
        (root / stash).rmdir()
        return
    if not name.startswith("windowstead-backup-") or any(c in name for c in "/\\:"):
        raise ValueError("invalid backup filename")

    if sys.platform == "win32":
        directory = root / stash
        if directory.lstat().st_file_attributes & stat.FILE_ATTRIBUTE_REPARSE_POINT:
            raise ValueError("backup directory is a reparse point")
        source = directory / name
        info = source.lstat()
        if not stat.S_ISREG(info.st_mode) or info.st_file_attributes & stat.FILE_ATTRIBUTE_REPARSE_POINT:
            raise ValueError("backup is not a regular file")
        os.rename(source, root / name)  # Windows fails if the destination exists.
        return

    libc = ctypes.CDLL(None, use_errno=True)
    if sys.platform == "darwin":
        rename_exclusive, flags = libc.renameatx_np, 0x4  # RENAME_EXCL
    elif sys.platform == "linux":
        rename_exclusive, flags = libc.renameat2, 0x1  # RENAME_NOREPLACE
    else:
        raise ValueError("atomic no-replace rename is unavailable on this platform")
    rename_exclusive.argtypes = [ctypes.c_int, ctypes.c_char_p, ctypes.c_int, ctypes.c_char_p, ctypes.c_uint]
    rename_exclusive.restype = ctypes.c_int
    root_fd = os.open(root, os.O_RDONLY | os.O_DIRECTORY)
    try:
        stash_fd = os.open(stash, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=root_fd)
        try:
            if not stat.S_ISREG(os.stat(name, dir_fd=stash_fd, follow_symlinks=False).st_mode):
                raise ValueError("backup is not a regular file")
            filename = os.fsencode(name)
            if rename_exclusive(stash_fd, filename, root_fd, filename, flags) != 0:
                raise OSError(ctypes.get_errno(), os.strerror(ctypes.get_errno()))
        finally:
            os.close(stash_fd)
    finally:
        os.close(root_fd)


if __name__ == "__main__":
    try:
        root, stash, *names = sys.argv[1:]
        recover_backup(Path(root), stash, names[0] if names else "")
    except (AttributeError, OSError, ValueError) as error:
        sys.exit(str(error))
