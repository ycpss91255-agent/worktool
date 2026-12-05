# M3 人類驗收清單

此清單供維護者記錄人工審閱；未勾選不代表通過。完整驗收判準與實機輸出見 [驗收文件](acceptance.md)。

- [ ] 記下本輪審查的完整 commit SHA，將 `https://github.com/ycpss91255/worktool/blob/<SHA>/README.md#架構與流程` 的 `<SHA>` 換成該 SHA 後開啟。逐張檢視[架構圖](diagram/architecture.drawio.svg)、[流程圖](diagram/flow.drawio.svg)及 [milestone 圖](diagram/milestone.drawio.svg)，確認文字可見且沒有「Text is not SVG」。逐一核對 README 的三組圖檔與編輯連結，將編輯連結中圖檔網址的分支名稱換成同一個 SHA，再確認各連結可用且指向對應的 `doc/diagram/*.drawio.svg`。從同一 SHA 取得三張 SVG，用 draw.io 逐一開啟內嵌圖源，確認三份均可編輯，並核對流程圖顯示的階段與連線與圖源一致。任何圖源無法開啟或連結指錯檔案，本項不通過。
- [ ] 審閱 #152–#156、#165–#169 的 RED／GREEN 證據內容。自動檢查只驗非空區塊、次序及完整集合；#156 的 RED 是事後 mutation，不代表原始 test-first。
- [ ] 審閱 3.2 與 3.7 的輸出，確認兩項皆從寫入的 `distrobox.conf` 驗證 `dev` 的七個 `HERDR_*` 均未設定，`other` 的七個均保留原值。見[驗收文件](acceptance.md#自動測試驗收)。
- [ ] 在 Ghostty 實機判斷開窗是否主觀順暢，並完成以下流程及記錄結果：
  1. 在原本的 host 終端與同一 checkout、工作目錄執行 `just test realbox --allow-real-box 5.2.1`，確認成功與 `backup-covers=5/5`，保存輸出中的 `backup=` 路徑。
  2. 在同一 host 終端、checkout 與工作目錄執行 `just test realbox --allow-real-box 5.2.2`，確認成功；此步自動檢查新 fish 並清理測試視窗。
  3. 自行開啟 Ghostty 新測試視窗，確認 `test -e /run/.containerenv -o -e /.dockerenv` 成立、`echo $FISH_VERSION` 有值，並記錄開窗是否順暢。若 host 已執行 herdr，先從 host herdr pane 保存 `herdr session list --json` 與 `herdr status server`。
  4. 確認同一 host herdr pane 的工作目錄在本次 checkout 內，再執行 `just box enter`。在手動進盒與 Ghostty 新視窗兩條路徑都查 `herdr status server` 與 `herdr session list --json`。若需啟動本輪盒內 server，先確認 `HERDR_SOCKET_PATH` 指向盒 HOME 下的 `.config/herdr/herdr.sock`，再從盒內啟動 `herdr`。啟動後重新在兩條路徑查詢。比對並記錄 socket 與 session，確認兩條路徑都只見盒內 server。此時可完成下方 VM 遠端查核。離開本輪進盒 shell 並關閉自行開啟的測試視窗。
  5. 回到原本同一 host 終端、checkout 與工作目錄執行 `just test realbox --allow-real-box 5.2.3`。有本輪盒內預設 server 時，還原會先停止它再移除盒子。若只剩殘留的 `herdr.sock`，還原會先確認所有權，再核對盒子已停止或 socket 連線遭拒，之後，隨本輪盒 HOME 一併清理。確認 `restore-files-ok=1`、`restore-window-ok=1`、`restore-ok=1`、`dev-gone=1`、`box-state after-cleanup: home=0 herdr=0`、`backup-removed=1` 與 `cleanup-rc=0`。若前次回 3 或遇到可復原的 exit 1，且已印出 `dev-gone=1` 與 `box-state after-cleanup: home=0 herdr=0`，保留該次輸出。重試成功時若印出 `dev-untouched=1`，將前次盒子清理證據與本次成功的還原和清理證據一併轉錄。若印出 `no-backup=1`，先對照 stderr 列出的路徑與 5.2.1 保存的 `backup=` 路徑。路徑不同時，回到原 UID 與 `TMPDIR` 重跑 5.2.3；單憑退出碼 0 無法確認還原完成。還原或清理未完成時，依診斷處理後重跑 5.2.3。
     核對 host 的 `~/.config/herdr` 是否回到執行前狀態。本輪建立的空掛載點應已移除，原本存在的目錄應保留。
- [ ] 新終端在盒內 fish，且 Ghostty 新視窗與 host herdr pane 手動進盒的 herdr 都只見盒內 session。缺少 host herdr server 或任一路徑的必要條件時，隔離維持待驗。
  - 開窗主觀結果：待驗（人工）。
  - 兩條路徑的 socket 與 session 比對與還原輸出（自動化部分）：本 head 的實機紀錄見 #22（以 PR #1210 head 完整 SHA 綁定）與 PR #1210 說明。
- [ ] VM 實機可用盒內專用金鑰連上遠端並列出該遠端專有的 agent。條件不足時維持待驗。

實機前提：使用解鎖且為使用中（`Active=yes`、`State=active`，未被 GDM greeter 等切走）的圖形桌面與已執行的 Ghostty，具備 distrobox、Ghostty、just 與 realbox help 所列工具。三個命令維持相同 UID、`TMPDIR`（未設定或空值時使用 `/tmp`）、HOME、XDG 設定及工作目錄；備份前確認執行中的 Ghostty 讀取驗收將編輯的同一設定根，且驗收終端的 `XDG_CACHE_HOME` 與該實例的環境一致，解析到同一個 cache 根目錄。設定根須為 `~/.config`（`XDG_CONFIG_HOME` 未設或為空時使用此路徑），或讓非預設設定根下的 `herdr` 成為指向 `~/.config/herdr` 完整絕對路徑的 symlink。確認 manifest 同名盒不存在，兩份 Ghostty 設定均無 worktool 受管區塊，勿並發修改備份或受管設定。此流程會建立並清除本輪盒子，並暫時改動真實設定。退出碼 3 是未判定，不勾選；條件不足時維持待驗。

首次進入本輪新建的 dev 盒時（含下方 VM 查核使用的盒子），盒內須能連線下載 herdr 的 GitHub Release 安裝資產。

- `5.2` 完整入口先檢查工具與桌面，在備份、建盒及改設定前回 3 時，盒子、設定及備份都維持原狀。補齊工具或回到解鎖的圖形桌面後重跑 5.2。套用後的開窗檢查回 3 時，完整入口仍會執行還原；還原後的視窗檢查也可能讓整輪回 3。依 `cleanup-rc` 判斷。`cleanup-rc=0` 時設定已還原，本輪盒子與備份已清除，排除原因後可重跑 5.2。還原視窗檢查回 3 且 `cleanup-rc=3` 時，設定已還原、本輪盒子已清理、備份保留，先排除原因並執行 `just test realbox --allow-real-box 5.2.3` 完成還原視窗驗證及備份清理，再執行 `just test realbox --allow-real-box 5.2`。
- `5.2.1` 工具與備份前置檢查通過後只建立備份，盒子及真實設定維持原狀。缺工具時在建立備份前回 3，既有備份維持原狀；補齊工具後重跑 5.2.1。設定根不受支援時在建立備份前回 1 並指出原因，修正設定根後重跑 5.2.1。
- `5.2.2` 缺少前置工具而回 3 時，盒子、設定及 5.2.1 的備份維持原狀；補齊工具後重跑 5.2.2。前置檢查通過後依序建盒、首次初始化、套用設定，最後才檢查桌面與新視窗。此時若回 3，或套用後的 namespace 檢查失敗，新盒、已套用的設定及備份均保留。排除診斷指出的問題後，先跑 5.2.3 完成還原，再從 5.2.1 重來。對應命令依序為 `just test realbox --allow-real-box 5.2.3`、`just test realbox --allow-real-box 5.2.1`。
- `5.2.3` 磁碟還原前置檢查要求 `distrobox just timeout awk sha256sum grep cut readlink cp rm rmdir mkdir id ps find cmp stat touch date sleep`，共用執行保護另要求 `mktemp`。缺少其中任何一項會在還原前回 3，已套用的設定維持套用，盒子及備份維持原狀。補齊工具後重跑 5.2.3。還原先停用 auto-enter 並還原磁碟設定；備份有 `processes-before` 時，接著以 `ghostty gapplication`、外部 `kill` 及共用的 `sleep` 與 `mktemp` 驗證還原後的視窗，再清理本輪盒子。若缺少視窗專用工具或視窗檢查因其他原因回 3，且清理成功，磁碟設定已還原、本輪盒子已清理、備份保留（`restore-files-ok=1`、`restore-window-ok=0`、`cleanup-rc=3`）。依診斷補齊開窗工具或回到解鎖的圖形桌面，排除原因後重跑 5.2.3，直到還原與清理成功。

獨立執行 5.2.2 時，若 assemble 失敗且仍列得到盒子或已有 `created-box`，依 stderr 指引先跑 5.2.3 完成還原，再從 5.2.1 重來。5.2.3 會依備份還原磁碟設定及清理本輪建立的空 Herdr 掛載點，並只自動刪除與本輪已確認的盒子 ID 相符的盒子。無法確認盒子所有權時，依診斷人工確認並處理盒子後，再重跑 5.2.3。

## VM 遠端實機證據

1. 在測試 VM 以 5.2.1、5.2.2 建好 dev 盒。準備一台與測試 VM 不同且可從盒內 SSH 連線的遠端主機，其 herdr 0.9.5 server 已執行，並有一個僅在該遠端存在的測試 agent。記下遠端 SSH alias、herdr session 名稱及 agent 名稱。
2. 確認盒內 `~/.ssh` 尚未建立或為盒 HOME 內的私有實體目錄。若已連結或掛載 host 的 SSH 設定，此 VM 結果維持待驗，改用 SSH 設定獨立的測試盒。在盒內以 `mkdir -p -m 700 ~/.ssh` 準備 SSH 目錄，再用 `ssh-keygen -t ed25519 -f ~/.ssh/id_ed25519_m3_vm` 建立本輪專用金鑰。將公鑰交給遠端管理者授權。盒內 SSH alias 將 `IdentityFile` 指向這把金鑰，使用 `IdentitiesOnly yes`，並依遠端提供的指紋確認 SSH 主機金鑰。盒內以 `ssh <alias> true` 確認能使用專用金鑰登入遠端。
3. 在同一盒內先確認 `HERDR_SOCKET_PATH` 指向盒 HOME 下的 `.config/herdr/herdr.sock`。路徑未確認時，維持待驗並停在此步。確認後執行 `herdr machine add <alias> --remote-session <session> --label <label>`，再以 `herdr machine status --json` 確認該 label 為 `reachable`。執行 `herdr --machine <label> agent list`，確認出現預先記下的遠端測試 agent。若盒內 server 尚未啟動，先啟動它，再以盒內的 `herdr agent list` 確認該 agent 只出現在遠端結果。
4. 保存可供複查的輸出與結束碼，並記錄到 #22 與 PR #1210 說明（不寫入本檔）。完成後撤銷遠端對專用公鑰的授權，並依 5.2.3 還原 VM 上的盒子與設定。CI sibling 替身與 VM 分別提供證據；實際安裝的 `herdr-machine` 輔助指令另待 [#1191](https://github.com/ycpss91255/worktool/issues/1191) 補驗。

- 測試日期、checkout SHA、VM 與遠端識別、SSH alias 與 machine label、各指令輸出與結束碼、VM 遠端實機結果：本 head 的實機紀錄見 #22（以 PR #1210 head 完整 SHA 綁定）與 PR #1210 說明。
- 待驗（人工）：實際安裝的 `herdr-machine` 輔助指令（[#1191](https://github.com/ycpss91255/worktool/issues/1191)）；開窗主觀順暢；維護者實體桌面的 5.2 隔離。

## 其餘 VM 驗收結果

- 5.1、5.3、5.4：本 head 的實機紀錄見 #22（以 PR #1210 head 完整 SHA 綁定）與 PR #1210 說明。

## 待驗（人工）

- 5.1 實體機延遲。
- Ghostty 開窗主觀順暢。
- 實體桌面的 5.2。
- F2：[#1191](https://github.com/ycpss91255/worktool/issues/1191) 實際安裝的 `herdr-machine` 輔助指令。
- [#1224](https://github.com/ycpss91255/worktool/issues/1224) 的決定。
