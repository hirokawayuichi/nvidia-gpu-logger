#!/usr/bin/env bash
# ============================================================================
# nvidia-gpu-logger.bash : NVIDIA GPU利用状況の記録・集計ツール（nvidia-smi を使用。NVIDIA社の公式ツールではありません）
# バージョン    : 1.0
# 動作環境      : bash / awk(gawk・mawk) / coreutils / nvidia-smi（Ubuntu・Rocky Linux 等の標準ツールのみ）
#
# 使い方:
#   sudo bash nvidia-gpu-logger.bash install           管理者: systemdデーモンとして常駐記録（ログ: /var/log/nvidia-gpu-usage）
#   bash nvidia-gpu-logger.bash install                一般ユーザー: crontabで毎分記録（ログ: ~/nvidia-gpu-usage）
#   bash nvidia-gpu-logger.bash uninstall              自動記録を停止・削除（インストール時と同じ権限で実行。ログは残す）
#   bash nvidia-gpu-logger.bash show [開始日 [終了日]]  期間の集計を画面に表示（省略時は記録開始〜現在。ファイルには書かない）
#   bash nvidia-gpu-logger.bash summarize              日ごと・月ごとの集計を書き込む（今日・今月の分は実行時点までの途中集計）
#   bash nvidia-gpu-logger.bash sample                 現在の状態を1回だけ記録（通常は自動実行）
#   bash nvidia-gpu-logger.bash version                バージョンを表示
# ============================================================================
#
# 出力ファイル（ログ保存先の中）:
#   raw/YYYY-MM-DD.csv        詳細ログ①：1分ごとの生ログ（GPU×プロセスごとに1行）
#                             その日の集計が済み、KEEP_RAW_DAYS 日を過ぎたら削除
#   daily/YYYY-MM-DD.csv      詳細ログ②：1日の集計（ユーザー×GPU機種ごとに1行。稼働率・温度・VRAM・ECC を含む）
#   daily/YYYY-MM.tar.gz      ARCHIVE_DAILY=1 のとき、終わった月の daily ファイルを1つにまとめた圧縮ファイル
#   gpu_monthly_summary.csv   簡易ログ：1か月1行（集計期間・GPU時間・GPUごとのGPU時間）
#
# 主な列の定義:
#   GPU使用時間(h)    そのユーザーがその機種のGPUを1枚以上使っていた経過時間
#   GPU時間(GPU・h)   使用GPU数×経過時間の合計（例: 4枚を2時間 → 8.00）。同じ機種の複数枚は合計
#   GPU別GPU時間      GPU1枚ごとのGPU時間を「番号:UUID=時間」の形で空白区切りに並べたもの
#   「使用中」＝計算プロセス（CUDA）がGPU上に存在していた時間（1分単位で判定。画面描画は含まない）

# ---- bash 以外（sh・dash など）で実行された場合はエラーで止める ----
# （このブロックだけは sh でも動く書き方にしている。sh はスクリプトを上から順に読むので、
#   bash 専用の書き方がある行に到達する前にここで止められる）
# BASH_VERSION が空＝bash 以外のシェルで実行されている
if [ -z "${BASH_VERSION:-}" ]; then
    # エラーを表示（>&2 で画面のエラー出力へ）
    echo "エラー: このスクリプトは bash 専用です。「bash $0 ...」で実行してください" >&2
    # 終了
    exit 1
# if の終わり
fi

# 未定義の変数を使ったらエラーで止める（変数名の打ち間違い防止）
set -u
# このツールのバージョン
VERSION="1.0"
# systemd から起動されると HOME が未設定のため、ユーザー情報からホームディレクトリを補う（取れなければ /）
HOME="${HOME:-$(getent passwd "$(id -u)" 2>/dev/null | cut -d: -f6)}"
# それでも空なら / にする
HOME="${HOME:-/}"
# root で実行中なら 1、一般ユーザーなら 0
IS_ROOT=$([ "$(id -u)" -eq 0 ] && echo 1 || echo 0)
# ログ保存先の既定値を決める（root、または一般ユーザーでも自分用ログがなく管理者用ログがある場合は管理者用）
if [ "$IS_ROOT" -eq 1 ] || { [ -d /var/log/nvidia-gpu-usage/raw ] && [ ! -d "$HOME/nvidia-gpu-usage" ]; }; then
    # 管理者用の保存先
    DEFAULT_LOG_DIR=/var/log/nvidia-gpu-usage
# それ以外（一般ユーザー）
else
    # 一般ユーザー用の保存先（ホーム配下）
    DEFAULT_LOG_DIR="$HOME/nvidia-gpu-usage"
# if の終わり
fi
# ログの保存先（環境変数 GPU_LOG_DIR があればそれを優先）
LOG_DIR="${GPU_LOG_DIR:-$DEFAULT_LOG_DIR}"
# 詳細ログ①（1分ごとの生ログ）を日付別に置くフォルダ
RAW_DIR="$LOG_DIR/raw"
# 詳細ログ②（1日の集計）を日付別に置くフォルダ
DAILY_DIR="$LOG_DIR/daily"
# 簡易ログ（1か月1行）のファイル
MONTHLY_CSV="$LOG_DIR/gpu_monthly_summary.csv"
# nvidia-smi のコマンド名（環境変数 NVIDIA_SMI で差し替え可能）
NVSMI="${NVIDIA_SMI:-nvidia-smi}"
# 記録の間隔（秒）。1回の記録＝この秒数分の使用とみなす
INTERVAL_SEC=60
# いま実行中の bash の絶対パス（systemd・crontab に書き込む用。OSによって場所が違うため決め打ちしない）
BASH_PATH="${BASH:-$(command -v bash)}"

# ---- 設定（必要に応じてインストール前に変更） ----
# 生ログを、その日の集計が済んでから何日残すか（0＝集計したらすぐ削除。7なら7日分は残す）
KEEP_RAW_DAYS=0
# 終わった月の daily ファイルを1つの圧縮ファイル（daily/YYYY-MM.tar.gz）にまとめるか（1＝まとめる、0＝まとめない）
ARCHIVE_DAILY=0
# まとめた圧縮ファイルを何か月分残すか（0＝すべて残す。12なら新しいほうから12か月分を残し、古いものは削除）
ARCHIVE_KEEP=0

# 生ログCSVの見出し行
RAW_HEADER="timestamp,gpu_index,gpu_name,gpu_uuid,gpu_util_pct,gpu_temp_c,gpu_mem_used_mib,gpu_mem_total_mib,ecc_mode,user,pid,process_name,process_mem_mib"
# 1日の集計（詳細ログ②）の見出し行
DAILY_HEADER="集計開始,集計終了,ユーザID,GPU機種名,GPU番号:UUID,最大同時使用GPU数,GPU使用時間(h),GPU時間(GPU・h),平均GPU稼働率(%),最大GPU稼働率(%),平均GPU温度(℃),最高GPU温度(℃),平均VRAM使用量(MiB/GPU),最大VRAM使用量(MiB/GPU),VRAM総容量(MiB/GPU),ECC,GPU別GPU時間(番号:UUID=GPU時間)"
# 簡易ログの見出し行
MONTHLY_HEADER="集計開始,集計終了,GPU時間(GPU・h),GPU別GPU時間(番号:UUID=GPU時間)"

# ============================================================================ sample：現在のGPU状態を1回分、生ログに記録
cmd_sample() {
    # 関数内だけで使う変数を宣言（out は書き込む行をためておく入れ物）
    local ts day gpus apps out=""
    # 現在時刻を分単位（秒は00固定）で取得（同じ分の二重記録を検出できるようにするため）
    ts=$(date '+%Y-%m-%d %H:%M:00')
    # 時刻の最初のスペースより前（日付部分）を取り出す
    day=${ts%% *}

    # 全GPUの 番号,機種名,UUID,稼働率,温度,VRAM使用量,VRAM総容量,ECC状態 を取得（見出し・単位なし）
    gpus=$("$NVSMI" --query-gpu=index,name,uuid,utilization.gpu,temperature.gpu,memory.used,memory.total,ecc.mode.current \
            --format=csv,noheader,nounits | sed 's/ *, */,/g') || { echo "nvidia-smi の実行に失敗しました" >&2; exit 1; }
    # ↑ sed で「, 」を「,」に詰める。nvidia-smi が失敗したらエラーを表示して終了

    # GPU上で計算中のプロセス一覧（GPUのUUID,PID,プロセス名,使用VRAM）を取得
    apps=$("$NVSMI" --query-compute-apps=gpu_uuid,pid,process_name,used_memory \
            --format=csv,noheader,nounits 2>/dev/null | sed 's/ *, */,/g; s/,/;/3g; s/;\([^;]*\)$/,\1/')
    # ↑ プロセス名にカンマがあっても列がずれないよう、3個目以降のカンマを ; にし、最後の1個だけカンマに戻す

    # プロセス一覧を「UUID,ユーザー,PID,名前,VRAM」の形にしてためる変数
    local plist="" auuid pid pname pmem user
    # プロセス一覧を1行ずつ読み、カンマで4つに分ける
    while IFS=',' read -r auuid pid pname pmem; do
        # PIDが空の行（プロセスなし）は飛ばす
        [ -z "${pid:-}" ] && continue
        # /proc/PID の所有者＝プロセスを実行しているユーザー名を取得（取れなければ unknown）
        user=$(stat -c %U "/proc/$pid" 2>/dev/null || echo unknown)
        # 1行分を plist に追加（$'\n' は改行）
        plist+="$auuid,$user,$pid,$pname,$pmem"$'\n'
    # ループの入力としてプロセス一覧を渡す
    done <<< "$apps"

    # GPU一覧の処理に使う変数を宣言
    local idx name uuid util temp mused mtotal ecc base found line
    # GPU一覧を1行ずつ読み、カンマで8つに分ける
    while IFS=',' read -r idx name uuid util temp mused mtotal ecc; do
        # UUIDが空の行は飛ばす
        [ -z "${uuid:-}" ] && continue
        # このGPUの共通部分（時刻〜ECC）を組み立てる
        base="$ts,$idx,$name,$uuid,$util,$temp,$mused,$mtotal,$ecc"
        # このGPUでプロセスが見つかったかの印（0＝まだ見つかっていない）
        found=0
        # プロセス一覧を1行ずつ見る
        while IFS= read -r line; do
            # 空行は飛ばす
            [ -z "$line" ] && continue
            # 行の先頭（最初のカンマまで＝UUID）がこのGPUと一致するか
            if [ "${line%%,*}" = "$uuid" ]; then
                # 一致したら「GPU情報＋ユーザー以降」を1行追加し、印を1にする
                out+="$base,${line#*,}"$'\n'; found=1
            # if の終わり
            fi
        # 内側ループの入力としてプロセス一覧を渡す
        done <<< "$plist"
        # プロセスがなかったGPUも、ユーザー欄を空にして1行記録（記録が動いていた証跡）
        [ $found -eq 0 ] && out+="$base,,,,"$'\n'
    # 外側ループの入力としてGPU一覧を渡す
    done <<< "$gpus"

    # 生ログのフォルダがなければ作る
    mkdir -p "$RAW_DIR"
    # 今日の生ログファイル名（例: raw/2026-12-07.csv）
    local f="$RAW_DIR/$day.csv"
    # ここから書き込み。( ... ) 9>>ロックファイル で、同時に1つの処理だけが書き込むようにする
    (
        # 排他ロックを取る（flock コマンドがなければロックなしで続行）
        if command -v flock >/dev/null; then flock 9; fi
        # 同じ分の記録がすでにあれば何もしない（二重記録の防止）
        [ -f "$f" ] && tail -n 500 "$f" | grep -q "^$ts," && exit 0
        # ファイルがまだなければ（その日の最初の記録なら）見出し行を書く
        [ -f "$f" ] || echo "$RAW_HEADER" > "$f"
        # ためた行をまとめて追記する
        printf '%s' "$out" >> "$f"
    # ロック用ファイルを9番で開いて ( ... ) に渡す
    ) 9>>"$RAW_DIR/.lock"
# cmd_sample の終わり
}

# ============================================================================ day_rows：1日分の生ログを集計し、1日の集計行を出力（見出しなし）
# 引数: 1つ目＝日付（YYYY-MM-DD）、2つ目＝集計終了の日時（省略時はその日の 23:59:59）
# （awk はPOSIX準拠の書き方のみ使用。gawk / mawk どちらでも動く）
day_rows() {
    # 引数の日付、集計終了の日時、その日の生ログのパス
    local day="$1" end="${2:-$1 23:59:59}" f="$RAW_DIR/$1.csv"
    # 生ログがなければ失敗として戻る
    [ -f "$f" ] || return 1
    # awk を起動。列区切りはカンマ、日付・集計終了日時・記録間隔を awk 内の変数 day, en, iv に渡す
    awk -F',' -v day="$day" -v en="$end" -v iv="$INTERVAL_SEC" '
    # 値が数字かどうかを判定する関数（[N/A] などを計算から除外するため）
    function isnum(v) { return v ~ /^[0-9]+(\.[0-9]+)?$/ }
    # 合計 s を件数 n で割った平均を小数1桁で返す関数（件数0なら空欄）
    function avg(s, n) { return n ? sprintf("%.1f", s / n) : "" }
    # 「A/B」形式の集合 cur に値 v を重複なく追加して返す関数（ECC状態の記録用）
    function addset(cur, v) { return (v == "" || index("/" cur "/", "/" v "/")) ? cur : (cur == "" ? v : cur "/" v) }
    # 1行目（見出し）は飛ばす
    NR == 1 { next }
    # ---- ここから各データ行ごとの処理 ----
    {
        # 1列目＝時刻、4列目＝GPUのUUID
        ts = $1; g = $4
        # UUIDごとに機種名（3列目）とGPU番号（2列目）を覚える
        gname[g] = $3; gidx[g] = $2
        # 「時刻＋GPU」の組をキーにする（SUBSEP は複合キー用の区切り文字）
        k = ts SUBSEP g
        # その時刻・そのGPUの記録があった印
        gseen[k] = 1
        # その時刻・そのGPUの 稼働率・温度・VRAM総容量・ECC状態 を覚える
        util[k] = $5; temp[k] = $6; tot[k] = $8; ecc[k] = $9
        # 10列目（ユーザー）が空でない＝誰かのプロセスがある行なら
        if ($10 != "") {
            # 「ユーザー＋GPU＋時刻」のキーを作る
            uk = $10 SUBSEP g SUBSEP ts
            # そのユーザーがその時刻にそのGPUを使っていた印
            seen[uk] = 1
            # プロセスのVRAM使用量（13列目）が数字なら足し込む（同じユーザーの複数プロセスは合計）
            if (isnum($13)) { mem[uk] += $13; memok[uk] = 1 }
        # if の終わり
        }
    # データ行ごとの処理の終わり
    }
    # ---- 全行を読み終えた後のまとめ処理 ----
    END {
        # GPUの数を数えながら、全GPUを配列 order に入れる
        ng = 0; for (g in gname) { ng++; order[ng] = g }
        # order をGPU番号の小さい順に並べ替える（挿入ソート）
        for (i = 2; i <= ng; i++) { x = order[i]; j = i - 1; while (j >= 1 && gidx[order[j]] + 0 > gidx[x] + 0) { order[j + 1] = order[j]; j-- } order[j + 1] = x }

        # 「ユーザー×GPU×時刻」の記録を1件ずつ処理
        for (uk in seen) {
            # キーを分解して ユーザー(u)・GPU(g)・時刻(t) に戻す
            split(uk, p, SUBSEP); u = p[1]; g = p[2]; t = p[3]
            # GPU状態を引くキー(k)、GPU機種名(m)、集計単位「ユーザー×機種」のキー(um)
            k = t SUBSEP g; m = gname[g]; um = u SUBSEP m
            # GPU×時間のサンプル数を+1（＝GPU時間の元）、GPU1枚ごとのサンプル数も+1（＝GPU別GPU時間の元）
            gs[um]++; pg[um SUBSEP g]++
            # 「ユーザー×機種×時刻」のキー
            umt = um SUBSEP t
            # その時刻を初めて数えるなら経過時間のサンプル数を+1（＝GPU使用時間の元。複数枚でも1回）
            if (!(umt in tseen)) { tseen[umt] = 1; es[um]++ }
            # その時刻に同時に使っていたGPU数を数え、最大値を残す（＝最大同時使用GPU数）
            c = ++cc[umt]; if (c > mx[um]) mx[um] = c
            # そのユーザーがそのGPUを使った印、そのGPUが誰かに使われた印
            used[u SUBSEP g] = 1; gused[g] = 1
            # 稼働率の 合計・件数・最大値 を更新
            if (isnum(util[k])) { us[um] += util[k]; un[um]++; if (!(um in umax) || util[k] + 0 > umax[um] + 0) umax[um] = util[k] }
            # 温度の 合計・件数・最大値 を更新
            if (isnum(temp[k])) { tsum[um] += temp[k]; tn[um]++; if (!(um in tmax) || temp[k] + 0 > tmax[um] + 0) tmax[um] = temp[k] }
            # VRAM使用量（GPU1枚あたり）の 合計・件数・最大値 を更新
            if (uk in memok) { ms[um] += mem[uk]; mn[um]++; if (!(um in mmax) || mem[uk] > mmax[um]) mmax[um] = mem[uk] }
            # VRAM総容量の最大値を残す
            if (isnum(tot[k]) && tot[k] + 0 > vt[um] + 0) vt[um] = tot[k]
            # ECC状態を記録（途中で変わった場合は Disabled/Enabled のように両方残す）
            ec[um] = addset(ec[um], ecc[k])
        # for の終わり
        }

        # 集計開始（その日の 0:00:00）。集計終了 en は引数で受け取った日時
        st = day " 00:00:00"
        # 「ユーザー×機種」ごとに1行出力
        for (um in gs) {
            # キーを分解して ユーザー(u)・機種(m) に戻す
            split(um, p, SUBSEP); u = p[1]; m = p[2]
            # 使ったGPUの「番号:UUID」一覧（lst）と「番号:UUID=GPU時間」一覧（plst）を、GPU番号順に作る（空白区切り）
            # tgh はGPUごとのGPU時間（小数2桁に丸めた値）の合計。GPU時間の列にはこれを使い、GPUごとの値の合計と必ず一致させる
            lst = ""; plst = ""; tgh = 0
            # 全GPUを番号順に見る
            for (i = 1; i <= ng; i++) {
                # i番目のGPU
                g = order[i]
                # この機種で、このユーザーが使ったGPUでなければ飛ばす
                if (gname[g] != m || !((u SUBSEP g) in used)) continue
                # 「番号:UUID」一覧に追加
                lst = lst (lst == "" ? "" : " ") gidx[g] ":" g
                # そのGPUのGPU時間（サンプル数×間隔÷3600 を小数2桁に丸めた値）
                v = sprintf("%.2f", pg[um SUBSEP g] * iv / 3600); tgh += v
                # 「番号:UUID=GPU時間」一覧に追加
                plst = plst (plst == "" ? "" : " ") gidx[g] ":" g "=" v
            # for の終わり
            }
            # 1行分を出力（GPU使用時間＝経過サンプル数×間隔÷3600、GPU時間＝GPUごとのGPU時間の合計）
            printf "%s,%s,%s,%s,%s,%d,%.2f,%.2f,%s,%s,%s,%s,%s,%s,%s,%s,%s\n", \
                st, en, u, m, lst, mx[um], es[um] * iv / 3600, tgh, \
                avg(us[um], un[um]), (um in umax ? umax[um] : ""), \
                avg(tsum[um], tn[um]), (um in tmax ? tmax[um] : ""), \
                avg(ms[um], mn[um]), (um in mmax ? sprintf("%d", mmax[um]) : ""), \
                vt[um], ec[um], plst
        # for の終わり
        }

        # 使われなかったGPU用に、全記録から VRAM総容量 と ECC状態 を集める
        for (k in gseen) {
            # キーからGPU(g)を取り出す
            split(k, p, SUBSEP); g = p[2]
            # VRAM総容量の最大値
            if (isnum(tot[k]) && tot[k] + 0 > gt[g] + 0) gt[g] = tot[k]
            # ECC状態（変化があれば両方）
            ge[g] = addset(ge[g], ecc[k])
        # for の終わり
        }
        # その日だれも使わなかったGPUを、機種ごとにまとめる
        for (i = 1; i <= ng; i++) {
            # i番目のGPUとその機種
            g = order[i]; m = gname[g]
            # 使われたGPUは飛ばす
            if (g in gused) continue
            # 「番号:UUID」一覧と、「番号:UUID=0.00」一覧に追加
            ul[m] = ul[m] (ul[m] == "" ? "" : " ") gidx[g] ":" g; ulh[m] = ulh[m] (ulh[m] == "" ? "" : " ") gidx[g] ":" g "=0.00"
            # VRAM総容量の最大値
            if (gt[g] + 0 > ut[m] + 0) ut[m] = gt[g]
            # ECC状態
            ue[m] = addset(ue[m], ge[g])
        # for の終わり
        }
        # 未使用GPUは、ユーザーID「-」・同時使用数0・使用時間0で機種ごとに1行出力（記録が動いていた証跡）
        for (m in ul) printf "%s,%s,-,%s,%s,0,0.00,0.00,,,,,,,%s,%s,%s\n", st, en, m, ul[m], ut[m], ue[m], ulh[m]
    # END の終わり
    }' "$f" | LC_ALL=C sort -t',' -k3,3 -k4,4
    # ↑ 結果を ユーザーID(3列目) → 機種名(4列目) の順に並べ替え（LC_ALL=C は言語設定で並び順が変わらないようにするため）
# day_rows の終わり
}

# ============================================================================ combine_rows：1日の集計行を、期間全体の「ユーザー×機種」に合算（標準入力から読む）
# 引数: 1つ目＝集計開始日時、2つ目＝集計終了日時
combine_rows() {
    # awk で合算（GPU時間・使用時間は合計、使用GPUは和集合、平均はGPU時間で重み付け、最大は最大値）
    awk -F',' -v st="$1" -v en="$2" '
    # 「番号:UUID」を空白区切りで並べた文字列を、GPU番号の小さい順に並べ替えて返す関数
    function sortlist(str,    a, n, i, j, x) { n = split(str, a, " "); for (i = 2; i <= n; i++) { x = a[i]; j = i - 1; while (j >= 1 && a[j] + 0 > x + 0) { a[j + 1] = a[j]; j-- } a[j + 1] = x } str = ""; for (i = 1; i <= n; i++) str = str (i > 1 ? " " : "") a[i]; return str }
    # 「A/B」形式の集合 cur に、「/」区切りの値 v の各要素を重複なく追加して返す関数（ECC状態用）
    function addset(cur, v,    a, n, i) { n = split(v, a, "/"); for (i = 1; i <= n; i++) if (a[i] != "" && !index("/" cur "/", "/" a[i] "/")) cur = (cur == "" ? a[i] : cur "/" a[i]); return cur }
    # 値が空でなければ、最大値 cur と比べて大きいほうを返す関数
    function vmax(cur, v) { return (v == "") ? cur : ((cur == "" || v + 0 > cur + 0) ? v : cur) }
    # ---- 1日の集計行を1行ずつ処理 ----
    {
        # 3列目＝ユーザー、4列目＝機種名、「ユーザー×機種」のキー
        u = $3; m = $4; um = u SUBSEP m
        # 5列目（番号:UUID の一覧）を分解
        n = split($5, g, " ")
        # 一覧の各GPUについて
        for (i = 1; i <= n; i++) {
            # その機種のGPUとして記録（期間中に存在したGPU）
            allg[m SUBSEP g[i]] = 1
            # ユーザーの行なら、そのユーザーが使ったGPUと、だれかに使われたGPUとして記録
            if (u != "-") { ug[um SUBSEP g[i]] = 1; usedg[m SUBSEP g[i]] = 1 }
        # for の終わり
        }
        # 17列目（番号:UUID=GPU時間 の一覧）を分解し、ユーザーの行ならGPUごとにGPU時間を合計
        n = split($17, h, " ")
        # 一覧の各要素（例: 1:GPU-xxxx=2.50）について
        for (i = 1; i <= n; i++) {
            # 「=」の位置
            e = index(h[i], "=")
            # 「=」より前（番号:UUID）をキー、後ろをGPU時間として、ユーザーの行なら合計
            if (e > 0 && u != "-") { pk = substr(h[i], 1, e - 1); pgh[um SUBSEP pk] += substr(h[i], e + 1) }
        # for の終わり
        }
        # VRAM総容量（15列目）とECC（16列目）は機種ごとにも記録（未使用GPUの行用）
        mvt[m] = vmax(mvt[m], $15); mec[m] = addset(mec[m], $16)
        # 未使用GPUの行（ユーザー「-」）はここまで
        if (u == "-") next
        # 「ユーザー×機種」の一覧に登録
        keys[um] = 1
        # GPU使用時間（7列目）とGPU時間（8列目）を合計
        ut[um] += $7; gh[um] += $8
        # 最大同時使用GPU数（6列目）の最大値
        mx[um] = vmax(mx[um], $6)
        # 平均稼働率（9列目）をGPU時間で重み付けして合計、最大稼働率（10列目）の最大値
        if ($9 != "") { su[um] += $9 * $8; wu[um] += $8 } umax[um] = vmax(umax[um], $10)
        # 平均温度（11列目）をGPU時間で重み付けして合計、最高温度（12列目）の最大値
        if ($11 != "") { sT[um] += $11 * $8; wT[um] += $8 } tmax[um] = vmax(tmax[um], $12)
        # 平均VRAM（13列目）をGPU時間で重み付けして合計、最大VRAM（14列目）の最大値
        if ($13 != "") { sM[um] += $13 * $8; wM[um] += $8 } mmax[um] = vmax(mmax[um], $14)
        # VRAM総容量の最大値と、ECC状態の集合
        vt[um] = vmax(vt[um], $15); ec[um] = addset(ec[um], $16)
    # 行ごとの処理の終わり
    }
    # ---- 全行を読み終えた後の出力 ----
    END {
        # 「ユーザー×機種」ごとに1行出力
        for (um in keys) {
            # キーを分解して ユーザー(u)・機種(m) に戻す
            split(um, p, SUBSEP); u = p[1]; m = p[2]
            # そのユーザーが使ったGPUの一覧（lst）と、「番号:UUID=GPU時間」の一覧（plst）を作る
            lst = ""; plst = ""
            # 期間中に存在したGPUを1つずつ見る
            for (k in allg) {
                # キーを分解して 機種(km)・GPU(kg) に戻す
                split(k, q, SUBSEP); km = q[1]; kg = q[2]
                # この機種で、このユーザーが使ったGPUでなければ飛ばす
                if (km != m || !((um SUBSEP kg) in ug)) continue
                # 一覧に追加
                lst = lst (lst == "" ? "" : " ") kg; plst = plst (plst == "" ? "" : " ") sprintf("%s=%.2f", kg, pgh[um SUBSEP kg])
            # for の終わり
            }
            # 1行分を出力（平均はGPU時間で重み付けした平均）
            printf "%s,%s,%s,%s,%s,%d,%.2f,%.2f,%s,%s,%s,%s,%s,%s,%s,%s,%s\n", \
                st, en, u, m, sortlist(lst), mx[um], ut[um], gh[um], \
                (wu[um] > 0 ? sprintf("%.1f", su[um] / wu[um]) : ""), umax[um], \
                (wT[um] > 0 ? sprintf("%.1f", sT[um] / wT[um]) : ""), tmax[um], \
                (wM[um] > 0 ? sprintf("%.1f", sM[um] / wM[um]) : ""), mmax[um], \
                vt[um], ec[um], sortlist(plst)
        # for の終わり
        }
        # 期間中だれも使わなかったGPUを機種ごとにまとめる
        for (k in allg) {
            # 使われたGPUは飛ばす
            if (k in usedg) continue
            # キーを分解して 機種(km)・GPU(kg) に戻す
            split(k, q, SUBSEP); km = q[1]; kg = q[2]
            # 機種ごとの未使用GPU一覧（番号:UUID と 番号:UUID=0.00）に追加
            ul[km] = ul[km] (ul[km] == "" ? "" : " ") kg; ulh[km] = ulh[km] (ulh[km] == "" ? "" : " ") kg "=0.00"
        # for の終わり
        }
        # 未使用GPUは、ユーザーID「-」・同時使用数0・使用時間0で機種ごとに1行出力
        for (m in ul) printf "%s,%s,-,%s,%s,0,0.00,0.00,,,,,,,%s,%s,%s\n", st, en, m, sortlist(ul[m]), mvt[m], mec[m], sortlist(ulh[m])
    # END の終わり
    }' | LC_ALL=C sort -t',' -k3,3 -k4,4
    # ↑ 結果を ユーザーID(3列目) → 機種名(4列目) の順に並べ替え
# combine_rows の終わり
}

# ============================================================================ total_line：1日の集計行（または合算した行）から簡易ログの1行を作る（標準入力から読む）
# 出力: 集計開始（最も早い集計開始）,集計終了（最も遅い集計終了）,GPU時間の合計,GPUごとのGPU時間の一覧（番号:UUID=時間）
total_line() {
    # awk で合計（未使用GPUの行「-」はGPU時間0のGPUとして一覧に含める）
    awk -F',' '
    # 「番号:UUID=時間」を空白区切りで並べた文字列を、GPU番号の小さい順に並べ替えて返す関数
    function sortlist(str,    a, n, i, j, x) { n = split(str, a, " "); for (i = 2; i <= n; i++) { x = a[i]; j = i - 1; while (j >= 1 && a[j] + 0 > x + 0) { a[j + 1] = a[j]; j-- } a[j + 1] = x } str = ""; for (i = 1; i <= n; i++) str = str (i > 1 ? " " : "") a[i]; return str }
    # ---- 行ごとの処理 ----
    {
        # 最も早い集計開始（1列目）と最も遅い集計終了（2列目）を覚える（日時は文字列の大小で比べられる）
        if (st == "" || $1 < st) st = $1; if ($2 > en) en = $2
        # 17列目（番号:UUID=GPU時間 の一覧）を分解
        n = split($17, h, " ")
        # 一覧の各要素について
        for (i = 1; i <= n; i++) {
            # 「=」の位置（なければ飛ばす）
            e = index(h[i], "="); if (e == 0) continue
            # 「=」より前をキー（番号:UUID）として、初めて見たGPUなら一覧の順番に登録
            k = substr(h[i], 1, e - 1); if (!(k in tg)) { tg[k] = 0; keys = keys (keys == "" ? "" : " ") k }
            # 未使用GPUの行（ユーザー「-」）でなければ、そのGPUのGPU時間と全体のGPU時間に足す
            if ($3 != "-") { tg[k] += substr(h[i], e + 1); gh += substr(h[i], e + 1) }
        # for の終わり
        }
    # 行ごとの処理の終わり
    }
    # ---- 全行を読み終えたら1行出力（行が1つもなければ何も出さない） ----
    END {
        # 行がなければ何もしない
        if (st == "") exit
        # GPUごとの「番号:UUID=時間」の一覧を作る
        n = split(keys, a, " "); lst = ""; for (i = 1; i <= n; i++) lst = lst (lst == "" ? "" : " ") sprintf("%s=%.2f", a[i], tg[a[i]])
        # 1行出力
        printf "%s,%s,%.2f,%s\n", st, en, gh, sortlist(lst)
    # END の終わり
    }'
# total_line の終わり
}

# ============================================================================ 1日の集計（daily）ファイルの共通処理
# 指定日の1日分の集計（集計終了が 23:59:59）が済んでいるか判定（その月が圧縮済みなら済み扱い）
day_done() {
    # 判定する日付と、その日の daily ファイル
    local d="$1" f="$DAILY_DIR/$1.csv"
    # その月の圧縮ファイルがあれば済み
    [ -f "$DAILY_DIR/${d:0:7}.tar.gz" ] && return 0
    # daily ファイルがあり、2行目（最初のデータ行）の集計終了がその日の 23:59:59 なら済み
    [ -f "$f" ] && [ "$(sed -n 2p "$f" | cut -d',' -f2)" = "$d 23:59:59" ]
# day_done の終わり
}

# 指定した月（YYYY-MM）の1日の集計行（見出しを除く）を、圧縮ファイルと daily ファイルからまとめて出力
month_daily_rows() {
    # 対象の月と、作業用の変数
    local m="$1" f
    # 圧縮ファイルがあれば、中身を展開しながらデータ行（日付で始まる行）だけを出力
    [ -f "$DAILY_DIR/$m.tar.gz" ] && tar -xzOf "$DAILY_DIR/$m.tar.gz" | grep '^[0-9]'
    # その月の daily ファイルを1つずつ
    for f in "$DAILY_DIR/$m"-*.csv; do
        # ファイルがあれば2行目以降（データ行）を出力
        [ -f "$f" ] && tail -n +2 "$f"
    # for の終わり
    done
    # 正常終了
    return 0
# month_daily_rows の終わり
}

# ============================================================================ update_month：指定した月の簡易ログの行を作り直す
update_month() {
    # 対象の月と、作業用の変数（line＝その月の簡易ログの行）
    local m="$1" line
    # その月の1日の集計行から簡易ログの1行を作る
    line=$(month_daily_rows "$m" | total_line)
    # 行が作れなければ何もしない
    [ -n "$line" ] || return 0
    # 簡易ログがまだなければ、BOM付きで見出し行を書いて作成（Excelで開いたときの文字化け対策）
    [ -f "$MONTHLY_CSV" ] || printf '\xef\xbb\xbf%s\n' "$MONTHLY_HEADER" > "$MONTHLY_CSV"
    # 見出し行はそのまま、その月の古い行を除き、新しい行を加えて日付順に並べ、一時ファイルへ
    { head -n 1 "$MONTHLY_CSV"; { tail -n +2 "$MONTHLY_CSV" | grep -v "^$m-"; echo "$line"; } | LC_ALL=C sort; } > "$MONTHLY_CSV.tmp"
    # 一時ファイルの内容で簡易ログを上書き（ファイルの所有者・権限はそのまま）
    cat "$MONTHLY_CSV.tmp" > "$MONTHLY_CSV"
    # 一時ファイルを削除
    rm -f "$MONTHLY_CSV.tmp"
# update_month の終わり
}

# ============================================================================ archive_daily：終わった月の daily ファイルを1つの圧縮ファイルにまとめる（ARCHIVE_DAILY=1 のとき）
archive_daily() {
    # まとめない設定なら何もしない
    [ "$ARCHIVE_DAILY" = 1 ] || return 0
    # 使う変数を宣言（cur＝今月、m＝処理する月、tmp＝作業用フォルダ、a＝圧縮ファイル）
    local cur m tmp a
    # 今月（YYYY-MM）
    cur=$(date +%Y-%m)
    # daily ファイルがある月を、重複なく古い順に1つずつ
    for m in $(ls "$DAILY_DIR" 2>/dev/null | grep '^[0-9]\{4\}-[0-9]\{2\}-[0-9]\{2\}\.csv$' | cut -c1-7 | LC_ALL=C sort -u); do
        # 今月以降はまだ終わっていないので飛ばす
        [[ "$m" < "$cur" ]] || continue
        # 圧縮ファイルの名前
        a="$DAILY_DIR/$m.tar.gz"
        # 作業用の一時フォルダを作る
        tmp=$(mktemp -d)
        # 圧縮ファイルがすでにあれば、中身を一時フォルダに展開（追加するため）
        [ -f "$a" ] && tar -xzf "$a" -C "$tmp"
        # その月の daily ファイルを一時フォルダにコピー
        cp "$DAILY_DIR/$m"-*.csv "$tmp"/
        # 一時フォルダの中身を圧縮ファイルにまとめ、できたらその月の daily ファイルを削除して、その旨を表示
        (cd "$tmp" && tar -czf "$a.tmp" "$m"-*.csv) && mv "$a.tmp" "$a" && rm -f "$DAILY_DIR/$m"-*.csv && echo "1日の集計を圧縮ファイルにまとめました: $(basename "$a")"
        # 一時フォルダを削除
        rm -rf "$tmp"
    # for の終わり
    done
    # 残す数が決まっていれば、古い圧縮ファイルから削除
    if [ "$ARCHIVE_KEEP" -gt 0 ] 2>/dev/null; then
        # 古い順の一覧のうち、新しいほうから ARCHIVE_KEEP 個を除いた残り（＝古いもの）を1つずつ
        for a in $(ls "$DAILY_DIR"/*.tar.gz 2>/dev/null | LC_ALL=C sort | head -n -"$ARCHIVE_KEEP"); do
            # 削除して、その旨を表示
            rm -f "$a" && echo "古い圧縮ファイルを削除しました: $(basename "$a")"
            # その月の生ログが残っていれば一緒に削除（残っていると、その月が再び集計されてしまうため）
            rm -f "$RAW_DIR/$(basename "$a" .tar.gz)"-*.csv
        # for の終わり
        done
    # if の終わり
    fi
# archive_daily の終わり
}

# ============================================================================ summarize：1日の集計（daily）と簡易ログ（月ごと）を書き込む
# 手動実行（引数なし）: 未集計の日に加え、今日の分も「実行時点まで」の途中集計として書き込む
# 自動実行（引数 auto）: 前日までの未集計の日だけを書き込む（デーモン・cron から呼ばれる）
# 途中集計の daily ファイルは、次回の集計時に最新の内容で上書きされる
cmd_summarize() {
    # 実行モード（auto なら自動実行）
    local mode="${1:-}"
    # 生ログのフォルダがなければ、その旨を表示して終了
    [ -d "$RAW_DIR" ] || { echo "生ログのフォルダがありません: $RAW_DIR"; return 0; }
    # 使う変数を宣言（today＝今日、now＝現在日時、d＝日付、f＝ファイル、end＝集計終了、months＝書き換えた月、cutoff＝生ログ削除の境目）
    local today now d f end months="" cutoff m n=0
    # 今日の日付と現在の日時
    today=$(date +%F); now=$(date '+%Y-%m-%d %H:%M:%S')
    # 集計ファイルの書き換えを同時に1つだけにするためのロックファイルを8番で開く
    exec 8>>"$LOG_DIR/.summary.lock"
    # 排他ロックを取る（flock コマンドがなければロックなしで続行）
    if command -v flock >/dev/null; then flock 8; fi
    # 1日の集計を置くフォルダを作る
    mkdir -p "$DAILY_DIR"
    # 生ログのファイルを日付順に1つずつ処理
    for f in "$RAW_DIR"/*.csv; do
        # ファイルが1つもない場合（*.csv がそのまま残る）は飛ばす
        [ -e "$f" ] || continue
        # ファイル名から日付部分を取り出す（例: 2026-12-07）
        d=$(basename "$f" .csv)
        # 未来の日付のファイルは飛ばす（時計のずれ対策）
        [[ "$d" > "$today" ]] && continue
        # 自動実行のときは今日の分は飛ばす（1日が終わってから集計する）
        [ "$mode" = auto ] && [ "$d" = "$today" ] && continue
        # 前日以前で、1日分の集計が済んでいれば飛ばす（二重集計の防止）
        [ "$d" != "$today" ] && day_done "$d" && continue
        # 集計終了の日時を決める（今日なら現在時刻、それ以外はその日の 23:59:59）
        if [ "$d" = "$today" ]; then end="$now"; else end="$d 23:59:59"; fi
        # 見出し行（BOM付き）と1日の集計行を一時ファイルに書き、できたら daily ファイルとして置き換える
        if { printf '\xef\xbb\xbf%s\n' "$DAILY_HEADER"; day_rows "$d" "$end"; } > "$DAILY_DIR/$d.csv.tmp"; then
            # 一時ファイルを daily ファイルに置き換え
            mv "$DAILY_DIR/$d.csv.tmp" "$DAILY_DIR/$d.csv"
            # 完了メッセージ（今日の分は途中集計であることを示す）
            if [ "$d" = "$today" ]; then echo "集計しました: $d（${now#* } までの途中集計）"; else echo "集計しました: $d"; fi
            # 書き換えた月を記録し、集計した日数を+1
            months+="${d:0:7}"$'\n'; n=$((n + 1))
        # 失敗した場合
        else
            # 一時ファイルを削除
            rm -f "$DAILY_DIR/$d.csv.tmp"
        # if の終わり
        fi
    # for の終わり
    done
    # 書き換えた月ごとに、簡易ログの行を作り直す
    for m in $(printf '%s' "$months" | LC_ALL=C sort -u); do
        # その月の簡易ログの行を更新し、その旨を表示
        update_month "$m" && echo "簡易ログを更新しました: $m"
    # for の終わり
    done
    # 1日も集計しなかった場合は、その旨を表示
    [ "$n" -eq 0 ] && echo "新たに集計する日はありません"
    # 生ログ削除の境目（この日付より前で、集計が済んだ生ログを削除。KEEP_RAW_DAYS=0 なら昨日以前すべて）
    cutoff=$(date -d "$today -$KEEP_RAW_DAYS days" +%F)
    # 生ログのファイルを1つずつ見る
    for f in "$RAW_DIR"/*.csv; do
        # ファイルが1つもない場合は飛ばす
        [ -e "$f" ] || continue
        # ファイル名から日付部分を取り出す
        d=$(basename "$f" .csv)
        # 削除対象の日付でなければ飛ばす（今日の分は必ず残る）
        [[ "$d" < "$cutoff" ]] || continue
        # 1日分の集計が済んでいる場合だけ削除する（集計前のデータは消さない）
        day_done "$d" || continue
        # 削除して、その旨を表示
        rm -f "$f" && echo "集計済みの生ログを削除しました: $d"
    # for の終わり
    done
    # 設定に応じて、終わった月の daily ファイルを圧縮ファイルにまとめる
    archive_daily
    # 正常終了
    return 0
# cmd_summarize の終わり
}

# ============================================================================ period_rows：期間内の1日の集計行を集める
# 1日分の集計が済んだ日は daily ファイル（または圧縮ファイル）から、今日とまだ集計していない日は生ログから計算する
# 引数: 1つ目＝開始日、2つ目＝終了日、3つ目＝今日の分の集計終了日時
period_rows() {
    # 引数と、使う変数を宣言
    local from="$1" to="$2" end="$3" today f d m
    # 今日の日付
    today=$(date +%F)
    # 期間にかかる月の圧縮ファイルを1つずつ
    for f in "$DAILY_DIR"/*.tar.gz; do
        # ファイルがなければ飛ばす
        [ -e "$f" ] || continue
        # ファイル名から月を取り出す
        m=$(basename "$f" .tar.gz)
        # 期間外の月なら飛ばす
        [[ "$m" < "${from:0:7}" || "$m" > "${to:0:7}" ]] && continue
        # 中身のデータ行のうち、期間内の日付の行だけを出力
        tar -xzOf "$f" | grep '^[0-9]' | awk -v f="$from" -v t="$to" '{ d = substr($0, 1, 10); if (d >= f && d <= t) print }'
    # for の終わり
    done
    # 1日の集計（daily）ファイルを1つずつ
    for f in "$DAILY_DIR"/*.csv; do
        # ファイルがなければ飛ばす
        [ -e "$f" ] || continue
        # ファイル名から日付を取り出す
        d=$(basename "$f" .csv)
        # 期間外、今日、または1日分の集計が済んでいない（途中集計の）日は飛ばす（それらは生ログから計算する）
        [[ "$d" < "$from" || "$d" > "$to" ]] && continue; [ "$d" = "$today" ] && continue; day_done "$d" || continue
        # データ行を出力
        tail -n +2 "$f"
    # for の終わり
    done
    # 生ログのファイルを1つずつ（今日の分と、まだ集計していない日の分）
    for f in "$RAW_DIR"/*.csv; do
        # ファイルがなければ飛ばす
        [ -e "$f" ] || continue
        # ファイル名から日付を取り出す
        d=$(basename "$f" .csv)
        # 期間外なら飛ばす
        [[ "$d" < "$from" || "$d" > "$to" ]] && continue
        # 今日なら指定された日時まで、まだ集計していない日はその日1日分を生ログから集計
        if [ "$d" = "$today" ]; then day_rows "$d" "$end"; elif ! day_done "$d"; then day_rows "$d"; fi
    # for の終わり
    done
    # 正常終了
    return 0
# period_rows の終わり
}

# ============================================================================ show：期間の集計を画面に表示するだけ（ファイルには書かない）
#   show                   記録がある最初の日から現在まで
#   show YYYY-MM-DD        その日1日分（今日なら現在まで）
#   show 開始日 終了日     期間を通算（終了日が今日なら現在まで）
# 表示は「詳細」（1日の集計と同じ列）と「合計」（簡易ログと同じ列）の2つ
cmd_show() {
    # 使う変数を宣言（from＝開始日、to＝終了日、today＝今日、end＝集計終了の日時、rows＝1日の集計行、merged＝合算した行）
    local from to today end rows merged
    # 今日の日付
    today=$(date +%F)
    # 引数の数で開始日・終了日を決める
    case $# in
        # 引数なし：記録がある最初の日（圧縮ファイル・daily・生ログの名前で最も古いもの）から今日まで
        0)  from=$(ls "$DAILY_DIR" "$RAW_DIR" 2>/dev/null | grep '^[0-9]\{4\}-[0-9]\{2\}' | LC_ALL=C sort | head -n 1 | cut -c1-10)
            # 圧縮ファイル（YYYY-MM.tar.gz）が最も古い場合は、その月の1日を開始日にする
            [[ "$from" =~ ^[0-9]{4}-[0-9]{2}\.t ]] && from="${from:0:7}-01"
            # 記録がまったくなければエラーを表示して戻る
            [ -n "$from" ] || { echo "記録がありません（場所: $LOG_DIR）" >&2; return 1; }
            # 終了日は今日
            to="$today" ;;
        # 引数1つ：その日だけ
        1)  from="$1"; to="$1" ;;
        # 引数2つ：指定期間
        *)  from="$1"; to="$2" ;;
    # case の終わり
    esac
    # 日付の形式（YYYY-MM-DD）でなければエラーを表示して戻る
    [[ "$from" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ && "$to" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || { echo "日付は YYYY-MM-DD の形式で指定してください" >&2; return 1; }
    # 終了日が今日以降なら現在時刻まで、それ以外は終了日の 23:59:59 まで
    if [[ ! "$to" < "$today" ]]; then end=$(date '+%Y-%m-%d %H:%M:%S'); else end="$to 23:59:59"; fi
    # 期間内の1日の集計行を集める
    rows=$(period_rows "$from" "$to" "$end")
    # 1行もなければエラーを表示して戻る
    [ -n "$rows" ] || { echo "記録がありません（期間: $from 〜 $to）" >&2; return 1; }
    # 期間全体の「ユーザー×機種」に合算
    merged=$(printf '%s\n' "$rows" | combine_rows "$from 00:00:00" "$end")
    # 詳細の見出しと行を表示
    echo "$DAILY_HEADER"; printf '%s\n' "$merged"
    # 空行をはさんで、合計（簡易ログと同じ列）の見出しと行を表示
    echo; echo "$MONTHLY_HEADER"; printf '%s\n' "$merged" | total_line
# cmd_show の終わり
}

# ============================================================================ daemon：常駐して1分ごとに記録（systemd から起動される）
cmd_daemon() {
    # 起動時に、前日までの未集計の日があれば集計（停止中に日付をまたいだ場合の取りこぼし防止）
    ( cmd_summarize auto ) || true
    # 日付が変わったかを判定するため、今日の日付を覚えておく
    local last_day; last_day=$(date +%F)
    # 無限ループ
    while :; do
        # 次の「分の区切り（0秒）」まで待つ（ずれが積み重ならないよう毎回計算）
        sleep $(( INTERVAL_SEC - $(date +%s) % INTERVAL_SEC ))
        # 1回分記録（( ) で囲み、失敗してもループは止めない）
        ( cmd_sample ) || true
        # 日付が変わっていたら
        if [ "$(date +%F)" != "$last_day" ]; then
            # 前日分を集計（失敗してもループは止めない）
            ( cmd_summarize auto ) || true
            # 今日の日付を覚え直す
            last_day=$(date +%F)
        # if の終わり
        fi
    # ループの終わり
    done
# cmd_daemon の終わり
}

# ============================================================================ install / uninstall
# 管理者モードのスクリプト設置先
INSTALL_PATH=/opt/nvidia-gpu-logger/nvidia-gpu-logger.bash
# systemd のサービス定義ファイル
SERVICE_FILE=/etc/systemd/system/nvidia-gpu-logger.service
# 一般ユーザーモードのスクリプト設置先（ホーム配下）
USER_INSTALL_PATH="$HOME/.local/share/nvidia-gpu-logger/nvidia-gpu-logger.bash"
# crontab 内で本ツールの行を見分けるための目印
CRON_TAG="# nvidia-gpu-logger"

# ---- 管理者モード：systemd デーモンとして登録 ----
cmd_install() {
    # root でなければ一般ユーザーモード（crontab）でインストール
    [ "$IS_ROOT" -eq 1 ] || { cmd_install_cron; return; }
    # nvidia-smi の絶対パスを調べる（なければ止める）
    local smi; smi=$(command -v "$NVSMI") || { echo "nvidia-smi が見つかりません" >&2; exit 1; }
    # systemctl がなければ止める
    command -v systemctl >/dev/null || { echo "systemd がありません" >&2; exit 1; }
    # ここから先は、どれか1つでも失敗したら止める
    set -e
    # 設置先とログのフォルダを作る
    install -d -m 755 "$(dirname "$INSTALL_PATH")" "$RAW_DIR" "$DAILY_DIR"
    # このスクリプト自身を設置先にコピー（すでにそこから実行中ならコピーしない）
    [ "$(readlink -f "$0")" = "$INSTALL_PATH" ] || install -m 755 "$0" "$INSTALL_PATH"
    # サービス定義を作成（Type=simple＝常駐、Restart=always＝異常終了しても10秒後に自動再起動）
    printf '[Unit]\nDescription=NVIDIA GPU usage logger\nAfter=multi-user.target\n[Service]\nType=simple\nEnvironment=NVIDIA_SMI=%s GPU_LOG_DIR=%s\nExecStart=%s %s daemon\nRestart=always\nRestartSec=10\n[Install]\nWantedBy=multi-user.target\n' \
        "$smi" "$LOG_DIR" "$BASH_PATH" "$INSTALL_PATH" > "$SERVICE_FILE"
    # systemd に設定を読み込ませる
    systemctl daemon-reload
    # 起動時に自動で開始するよう登録
    systemctl enable nvidia-gpu-logger.service
    # 今すぐ（再）起動（更新インストール時も新しいスクリプトで動くように restart）
    systemctl restart nvidia-gpu-logger.service
    # GPUの永続化モードをON（nvidia-smi の応答が速く安定する）。失敗しても無視
    "$smi" -pm 1 >/dev/null 2>&1 || true
    # 完了メッセージ
    echo "インストール完了（systemd デーモン、バージョン $VERSION）。状態確認: systemctl status nvidia-gpu-logger"
    # 確認方法の案内
    echo "1分後に $RAW_DIR/$(date +%F).csv に記録が増えていることを確認してください。"
# cmd_install の終わり
}

# ---- 一般ユーザーモード：crontab に登録 ----
cmd_install_cron() {
    # crontab コマンドがなければ止める
    command -v crontab >/dev/null || { echo "crontab がありません。管理者に sudo でのインストールを依頼してください" >&2; exit 1; }
    # nvidia-smi の絶対パスを調べる（cron は PATH が最小限なので絶対パスで指定する）
    local smi; smi=$(command -v "$NVSMI") || { echo "nvidia-smi が見つかりません" >&2; exit 1; }
    # 設置先とログのフォルダを作る
    mkdir -p "$(dirname "$USER_INSTALL_PATH")" "$RAW_DIR" "$DAILY_DIR" || exit 1
    # このスクリプト自身をホーム配下にコピー（すでにそこから実行中ならコピーしない）
    [ "$(readlink -f "$0")" = "$USER_INSTALL_PATH" ] || install -m 755 "$0" "$USER_INSTALL_PATH" || exit 1
    # cron から呼ぶときの共通部分（ログ保存先・nvidia-smi・bash のパスを明示）
    local run="GPU_LOG_DIR=$LOG_DIR NVIDIA_SMI=$smi $BASH_PATH $USER_INSTALL_PATH"
    # 既存の crontab から本ツールの行を除き、新しい行を加えて登録し直す
    { crontab -l 2>/dev/null | grep -v "$CRON_TAG" || true
      # 毎分0秒：1回分記録（エラーは cron.log に残す）
      echo "* * * * * $run sample >>$LOG_DIR/cron.log 2>&1 $CRON_TAG"
      # 毎日0:10：前日までの未集計の日を集計
      echo "10 0 * * * $run summarize auto >>$LOG_DIR/cron.log 2>&1 $CRON_TAG"
    # 組み立てた内容を crontab に登録（禁止されていれば失敗メッセージを出して止める）
    } | crontab - || { echo "crontab に登録できません（利用が禁止されている可能性があります）" >&2; exit 1; }
    # 完了メッセージ
    echo "インストール完了（crontab、バージョン $VERSION）。1分後に $RAW_DIR/$(date +%F).csv に記録が増えていることを確認してください。"
    # 注意事項
    echo "※ 権限の設定によっては他のユーザーのプロセスが見えない場合があります。他の人のGPU使用中に記録を確認してください。"
# cmd_install_cron の終わり
}

# ---- アンインストール ----
cmd_uninstall() {
    # root の場合：systemd デーモンを停止・削除
    if [ "$IS_ROOT" -eq 1 ]; then
        # サービスを停止し、自動起動を解除（未登録でもエラーにしない）
        systemctl disable --now nvidia-gpu-logger.service >/dev/null 2>&1 || true
        # サービス定義とスクリプト本体を削除
        rm -f "$SERVICE_FILE" "$INSTALL_PATH"
        # systemd に変更を反映
        systemctl daemon-reload
    # 一般ユーザーの場合：crontab から削除
    else
        # crontab から本ツールの行だけを取り除いて登録し直す
        { crontab -l 2>/dev/null | grep -v "$CRON_TAG" || true; } | crontab -
        # ホーム配下のスクリプト本体を削除
        rm -f "$USER_INSTALL_PATH"
    # if の終わり
    fi
    # 完了メッセージ（記録済みのログは消さない）
    echo "アンインストール完了（記録済みのログ $LOG_DIR は残しています）"
# cmd_uninstall の終わり
}

# ============================================================================ 入口：1つ目の引数で処理を振り分け
case "${1:-}" in
    # install → インストール（root なら systemd、一般ユーザーなら crontab）
    install)   cmd_install ;;
    # uninstall → アンインストール
    uninstall) cmd_uninstall ;;
    # sample → 1回分記録
    sample)    cmd_sample ;;
    # summarize [auto] → 1日の集計と簡易ログを書き込む
    summarize) cmd_summarize "${2:-}" ;;
    # show [開始日 [終了日]] → 期間の集計を表示（1つ目の引数 show を取り除いて残りを渡す）
    show)      shift; cmd_show "$@" ;;
    # daemon → 常駐して記録（systemd から起動される）
    daemon)    cmd_daemon ;;
    # version / --version / -v → バージョンを表示
    version|--version|-v) echo "nvidia-gpu-logger.bash バージョン $VERSION" ;;
    # それ以外（引数なし・不明な引数）→ 冒頭の使い方（2行目から次の区切り線まで）を表示して終了
    *)         awk 'NR == 1 { next } { print } NR > 2 && /^# =+$/ { exit }' "$0"; exit 1 ;;
# case の終わり
esac
