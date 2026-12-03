# worktool

worktool 的名詞表，區分盒內工具的設定與使用者自己的設定及憑證。

## Language

**tool config**:
盒內工具的設定，例如 fish、nvim 的設定。
_Avoid_: dotfiles

**user config**:
使用者自己的設定與憑證，例如 `~/.ssh`、金鑰、token，以及依 [ADR-0026](doc/adr/0026-box-multiplexer-herdr.md) 按項目共享的 herdr 設定。
_Avoid_: dotfiles
