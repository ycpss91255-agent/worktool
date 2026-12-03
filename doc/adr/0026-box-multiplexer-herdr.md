# 0026 盒內多工器為 herdr，以環境與 HOME 隔離

- 狀態：已採納（2026-12-02）；取代 [ADR 0002](0002-box-owns-its-home.md) 決策 4（盒內 `TMUX_TMPDIR`）及其補記
- 討論：#1124（以 herdr 取代 tmux 的決策記錄）；實作拆分：#1126、#1128-#1133、#1135、#1137
- 依據：不變量 [ADR-0006](0006-invariant-host-box-separation.md)「host 與盒子互不干擾」（執行期狀態不得與 host 共用）。

## 背景

worktool 對 tmux 的依賴多半是隔離而非功能：產品從不自動啟動多工器（#179），只是盒內裝套件、設 `TMUX_TMPDIR` 讓盒內 socket 不落在與 host 共用的 `/tmp`，並在 host 側 `distrobox.conf` 與盒內 profile.d / fish conf.d 兩道丟掉 host pane 的 `TMUX`、`TMUX_PANE`（ADR 0002 決策 4 與補記）。

維護者於 #1124 決定在 M3 內以 herdr 取代 tmux，tmux 完全移除、無過渡。herdr 的隔離面與 tmux 不同：

- socket 不在 `/tmp`，而在 config 目錄：預設 `~/.config/herdr/herdr.sock`，具名 session 在 `~/.config/herdr/sessions/<name>/herdr.sock`。盒子有獨立 HOME（ADR 0002 決策 1），所以盒內預設 server 天然與 host 分開，`/tmp` 共用問題不存在。
- socket 解析順序是 `--session`、`HERDR_SOCKET_PATH`、`HERDR_SESSION`、預設。herdr 會往每個 pane 注入 `HERDR_ENV`、`HERDR_SOCKET_PATH`、`HERDR_WORKSPACE_ID`、`HERDR_TAB_ID`、`HERDR_PANE_ID`、`HERDR_BIN_PATH`，而 `distrobox enter` 會把呼叫端環境整批帶進盒內，所以從 host 的 herdr pane 進盒時，盒內 `herdr` 會拿到指向 host socket 的 `HERDR_SOCKET_PATH`。與 TMUX 洩漏同型，洩漏在環境、不在執行檔。
- herdr 沒有 apt 套件，不能放進 `box/dev.ini` 的 `additional_packages`，要以固定版本二進位供應。
- herdr 的 `herdr.sock` 與 `sessions/` 和使用者設定同在 `~/.config/herdr`，設定共享時必須避免連帶共享 socket。

## 決策

1. 盒內多工器為 herdr，不裝 tmux。tmux 完全移除、無過渡；host 的 `~/.tmux.conf` 保持原狀（ADR 0004、ADR 0006）。
2. 隔離機制（本機 socket 層，保證並有測試）：
   - 盒子使用自己的 HOME（ADR 0002 決策 1），盒內 herdr 的 socket 與 sessions 因此落在盒 HOME 底下。
   - 建立盒子時釘死 `HERDR_SOCKET_PATH` 指向盒 HOME 底下的 socket（#1129）。
   - 兩道 `HERDR_*` 清除：host 側 `distrobox.conf` 的受管區塊在進盒時清掉 `HERDR_*`（#1131），盒內登入 shell 的 profile.d / fish conf.d 是第二道，`HERDR_SOCKET_PATH` 只在指向盒子自己的 socket 時保留，否則連同其他 `HERDR_*` 一併清掉（#1132）。
   - 不固定具名 session：使用預設 session，socket 由 `HERDR_SOCKET_PATH` 釘死。
   - 判準是「盒內 `herdr session list`、`herdr status` 只見自己的 server，socket 在盒 HOME 底下」，並必測負向案例：host herdr pane 的 `HERDR_SOCKET_PATH` 不得讓盒內 CLI 連到 host server（#1133）。
3. herdr 二進位預烘進 box 映像：固定版本 0.9.5（除非有更新的 stable）、驗證 sha256、amd64 與 arm64 雙架構；盒內關閉 `herdr update` 與自動更新；上游以固定版本接受，不 fork（#1126、#1128）。
4. 遠端模型：box 可經 `herdr --remote` 或 `herdr machine`（ssh）連遠端 herdr server。盒預設不連結 host 的 `~/.ssh`，使用者在盒內自建專用金鑰連遠端與 GitHub；盒內 ssh 設定盡力拒絕解析到 host 的目標（#1130）。遠端正向案例由 CI 替身（sibling 容器含 sshd 與固定版本 herdr，#1135）與實機（VM）證據各驗一次。
5. 保證邊界：本機 socket 層（決策 2）是保證，有測試。網路層不在保證內：使用者蓄意把 host 已授權的金鑰放進盒內，再 ssh 回 host，不在保證內。distrobox 照原樣使用、不修改，也不另開網路命名空間。
6. 舊 tmux 隔離產物的遷移：host `distrobox.conf` 中 ADR 0002 補記建立的 tmux 受管區塊，在 `just box setup` 時遷移為 herdr 區塊或清除，不留 tmux 殘餘（#1131）；盒內 `TMUX_TMPDIR` 與 tmux 套件隨 `box/dev.ini` 移除（#1128）。
7. 盒內設定共享（#1137）。有獨立 HOME 的盒子從 host 的 `~/.config/herdr/` 逐項連結 `config.toml`、`status.sh`、`lib_stat.sh`、`shell/`、`plugins/`。這五項是使用者已安裝的 user config。盒 HOME 下的 `.config/herdr` 是實體目錄，存放 socket 與 `sessions/`，machine catalog 則留在盒 HOME 的 `.local/state/herdr/`。狀態檔 `link=` 只能共享前述五個 herdr 設定項目，會略過指向其父目錄或執行期狀態的項目。來源的連結鏈若懸空、經過 host HOME 以外或指向 herdr 執行期狀態，會警告並略過該項。盒內 sh／Bash 及 fish 的啟動設定從盒 HOME 下的 `shell/` 載入各自的 `herdr-machine` 輔助檔。
   - 連結守門保護盒 HOME 下 herdr 使用的路徑。依 #1187，隨附清單新建的獨立 HOME dev box 也會遮蔽 host Herdr 設定目錄的原路徑與 `/run/host` 路徑，並只掛回允許共享的設定項目。

## 影響

- ADR 0002 決策 3 的預設 user config 清單移除 `.ssh`（#1130），並加入決策 7 的五個 herdr 設定項目（#1137）。
- 多一個供應鏈與網路依賴：二進位來源、版本與 sha256 要隨 box 映像維護，與 ADR 0011（host 最小依賴）、ADR 0013（相容性）、ADR 0021 至 0023（套件快取與映像建置）一併考量。
- 誤對 host server 下 `herdr server stop` 會殺掉 host 全部 pane，風險高於 tmux，所以洩漏矩陣必須涵蓋 `session list`、`status`、`pane list`、`server stop`。
- 測試判準由「`tmux ls` 不列對方」改為決策 2 的判準；`herdr` 無參數會開 TUI，測試只用 `server`、`session list`、`status`、`api` 等非互動入口。
- ADR 0006 的例子與待補清單改引本 ADR，性質本身不變。

## 被否決的方案

- 維持 tmux：與維護者的決定不符；herdr 才有原生的 agent pane 控制，這是換用的收益（屬 M5 之後的設計，不在 M3 範圍）。
- 以具名 session 隔離：多一個要維持一致的名稱，且 `HERDR_SESSION` 本身也是洩漏面；改為預設 session 加釘死 socket。
- 另開網路命名空間以保證網路層隔離：要修改 distrobox 的使用方式，維護者決定照原樣使用、改在本 ADR 寫明保證邊界。
