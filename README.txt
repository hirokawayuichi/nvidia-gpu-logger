================================================================================
 ngl  NVIDIA GPU Usage Logger  -  User Guide
 Version 2.3
 Copyright: Designed by Y.H., coded with Anthropic Claude.
================================================================================

Contents
  1. Overview
  2. Requirements
  3. Installation
  4. Verifying operation
  5. Commands
  6. Output files
  7. Reading the simple log (gpu_monthly_summary.csv)
  8. Reading the daily summary (daily/YYYY-MM-DD.csv)
  9. Reading the raw log (raw/YYYY-MM-DD.csv)
 10. When a GPU counts as "in use"
 11. Settings
 12. Updating and uninstalling
 13. Troubleshooting
 14. Notes


--------------------------------------------------------------------------------
1. Overview
--------------------------------------------------------------------------------
This tool records NVIDIA GPU usage every minute and summarizes it per day and
per month.

  - Detailed log 1 (raw log)      : per-minute records, one file per day
  - Detailed log 2 (daily summary): who used which GPU and how much (GPU-hours,
                                    GPU usage time, utilization, temperature,
                                    VRAM, ECC), one file per day
  - Simple log (monthly)          : one row per month with only the period,
                                    GPU-hours and GPU-hours per GPU

  - Everything is in one shell script (ngl). No Python or
    other extra software is needed.
  - NVIDIA GPUs only (uses nvidia-smi). GPUs from other vendors such as AMD are
    not supported. This is not an official NVIDIA tool.
  - It runs as a systemd daemon with administrator (root) privileges and
    records the usage of all users on the machine in one place
    (/var/log/NVIDIA-GPU-LOGGER/).
  - Installation turns it into the command "ngl", which you can run from any
    directory, e.g. "ngl show".


--------------------------------------------------------------------------------
2. Requirements
--------------------------------------------------------------------------------
  - OS           : Common Linux distributions (Ubuntu, Rocky Linux, RHEL, ...)
  - Required     : bash, awk (gawk or mawk), coreutils, tar, gzip,
                   flock (part of util-linux),
                   nvidia-smi (included with the NVIDIA driver)
                   These are normally installed by default.
  - systemd
  - Installation needs administrator (root) privileges (sudo).
  - The script requires bash. If run with sh (sh ngl), it
    prints an error and stops.


--------------------------------------------------------------------------------
3. Installation
--------------------------------------------------------------------------------
To change the settings (section 11), edit the top of the script before
installing.

On the server, run these two commands in order:

  1. Download ngl from GitHub (it is saved in the current directory)
       curl -fsSLO https://raw.githubusercontent.com/hirokawayuichi/nvidia-gpu-logger/main/ngl
     Without curl, wget does the same:
       wget -qO ngl https://raw.githubusercontent.com/hirokawayuichi/nvidia-gpu-logger/main/ngl

  2. Install
       sudo bash ngl install

  - The script is copied to /usr/local/bin/ngl as the command "ngl".
    After installing, you may delete the downloaded ngl (uninstall and
    distclean run from the installed ngl).
  - It is registered and started as the systemd service "nvidia-gpu-logger".
  - Recording resumes automatically after a reboot.
  - Logs are stored in /var/log/NVIDIA-GPU-LOGGER/.
  - Usage by all users on the machine is recorded.
  - If you run it without sudo, it runs itself again with sudo.
  - Piping the download straight into bash ("curl ... | sudo bash") does
    not work, because ngl cannot then copy itself to /usr/local/bin. Always
    download it as a file first.


--------------------------------------------------------------------------------
4. Verifying operation
--------------------------------------------------------------------------------
One or two minutes after installation, check that records are being added.

  Show the last lines of today's raw log:
    tail /var/log/NVIDIA-GPU-LOGGER/raw/$(date +%F).csv

  Service status:
    systemctl status nvidia-gpu-logger

  Today's summary so far:
    ngl show $(date +%F)

  While someone else is using a GPU, check the "user" column of the raw log
  to confirm that other users' processes are recorded.


--------------------------------------------------------------------------------
5. Commands
--------------------------------------------------------------------------------
  sudo bash ngl install                     Install
  ngl uninstall                             Stop recording and remove ngl (logs kept)
  ngl distclean                             Stop recording, remove ngl and the logs
                                            (asks before deleting the logs)
  ngl                                       Print GPU-hours from the start of
                                            recording up to now (same as show)
  ngl show                                  Print GPU-hours from the start of
                                            recording up to now
  ngl show DATE                             Print one day (today: up to now)
  ngl show FROM TO                          Print GPU-hours for a period
  ngl summarize                             Write the daily summaries and the
                                            simple log (today and this month
                                            are written up to now as partial)
  ngl sample                                Record once now (normally automatic)
  ngl version                               Show the version
  ngl help                                  Show usage

  Dates use the format YYYY-MM-DD (e.g. 2026-12-07). A date that does not
  exist (e.g. 2026-02-30), a start date after the end date, or more than
  two dates is an error.

[Commands that need root]
  install, uninstall, distclean, summarize and sample need root privileges.
  When run by a regular user, they run themselves again with sudo (you are
  asked for your password). You do not need to type "sudo ngl ...".
  Note: on Rocky Linux, sudo does not search /usr/local/bin, so "sudo ngl"
  fails with "command not found". Type "ngl ..." without sudo instead.
  show, version and help can be run by any user.

[show vs. summarize]
  show      : only prints to the screen; no files are changed.
  summarize : writes the daily summaries (daily) and the simple log. The
              previous day is summarized automatically every day, so you
              normally do not need to run it. When run manually, today and the
              current month are also written up to now (replaced with the
              latest values at the next summary).

[show output]
  One line for the given period, in the same format as the simple log
  (section 7):
    period start,period end,total GPU-hours,GPU-hours per GPU (one column each)
  For a per-user breakdown, utilization, etc., see the daily summary files.

  Example: summary for December 2026
    ngl show 2026-12-01 2026-12-31

  To view logs stored in another directory:
    GPU_LOG_DIR=/path/to/dir ngl show ...


--------------------------------------------------------------------------------
6. Output files
--------------------------------------------------------------------------------
Location: /var/log/NVIDIA-GPU-LOGGER/

  gpu_monthly_summary.csv   Simple log, one row per month (section 7)
  daily/YYYY-MM-DD.csv      Daily summary, one file per day (section 8)
  daily/YYYY-MM.tar.gz      Compressed bundle of a completed month's daily
                            summaries (only if ARCHIVE_DAILY=1; section 11)
  raw/YYYY-MM-DD.csv        Raw log, one file per day (section 9)
  raw/.lock, .summary.lock  Lock files preventing concurrent writes
                            (empty; do not delete). raw/.lock is shared
                            by recording and summarizing, so a manual
                            "summarize" started during a recording waits
                            a few seconds until the recording is done

  - Summary timing: the previous day is summarized right after midnight.
    Days missed because the machine was off are summarized at the next run.
  - Raw logs are deleted automatically once the day has been summarized (the
    number of days to keep can be changed with KEEP_RAW_DAYS; section 11).
  - CSV files are UTF-8. The simple log and daily summaries have a BOM so Excel
    opens them correctly.


--------------------------------------------------------------------------------
7. Reading the simple log (gpu_monthly_summary.csv)
--------------------------------------------------------------------------------
One row = one month, totals of all users. Column headers are in Japanese;
the meanings are:

  Header (Japanese)                 Meaning
  --------------------------------  --------------------------------------
  集計開始                          00:00:00 of the first recorded day
  集計終了                          23:59:59 of the last recorded day
                                    (for a partial current month, the summary time)
  GPU時間(GPU・h)                   Total GPU-hours in the month (all GPUs)
  GPU別GPU時間                      GPU-hours per GPU, one column per GPU in
  (番号:GPU名:UUID=GPU時間)         the form "index:GPU name:UUID=hours"
                                    (as many columns as there are GPUs),
                                    e.g. 0:NVIDIA RTX 2000 Ada Generation:GPU-xxxx=1.00
                                    GPUs not used that month show =0.00

  Example (two GPUs):
    2026-11-03 00:00:00,2026-11-30 23:59:59,3.00,0:NVIDIA RTX 2000 Ada Generation:GPU-aaaa=1.00,1:NVIDIA RTX PRO 6000 Blackwell Max-Q Workstation Edition:GPU-bbbb=2.00

  - GPU時間(GPU・h) equals the sum of the per-GPU values.

  - If the tool was installed mid-month, the period starts on the first
    recorded day.
  - The current month's row is updated by the automatic daily summary (up to
    the previous day) and by a manual "summarize".


--------------------------------------------------------------------------------
8. Reading the daily summary (daily/YYYY-MM-DD.csv)
--------------------------------------------------------------------------------
One row = the day x one user x one GPU model. Multiple GPUs of the same model
are combined into one row.

  Header (Japanese)          Meaning
  -------------------------  ----------------------------------------------
  集計開始                   00:00:00 of the day
  集計終了                   23:59:59 of the day (for a partial today, the
                             summary time)
  ユーザID                   User ID that ran the GPU process
                             "-" = GPUs nobody used that day (see below)
  GPU機種名                  GPU model, e.g. NVIDIA RTX PRO 6000 Blackwell ...
  GPU番号:UUID               Index and UUID of the GPUs used (space separated)
  最大同時使用GPU数          Maximum number of GPUs used at the same time
  GPU使用時間(h)             GPU usage time: elapsed hours with at least one
                             GPU in use
  GPU時間(GPU・h)            GPU-hours: sum of (GPUs in use x elapsed time);
                             for several GPUs of the same model, their total
  平均GPU稼働率(%)           Average GPU utilization while in use
  最大GPU稼働率(%)           Maximum GPU utilization while in use
  平均GPU温度(℃)            Average GPU temperature while in use
  最高GPU温度(℃)            Maximum GPU temperature while in use
  平均VRAM使用量(MiB/GPU)    Average VRAM used by the user's processes, per GPU
  最大VRAM使用量(MiB/GPU)    Maximum VRAM used by the user's processes, per GPU
  VRAM総容量(MiB/GPU)        Total VRAM per GPU
  ECC                        ECC setting (Enabled / Disabled). If it changed
                             during the day, both are shown (Disabled/Enabled)
  GPU別GPU時間               GPU-hours per GPU (index:UUID=hours, space
  (番号:UUID=GPU時間)        separated); GPU時間(GPU・h) equals their sum

[GPU usage time vs. GPU-hours: example]
  A user runs 2 GPUs for 60 minutes and a third GPU for 30 of those minutes:
    GPU usage time (GPU使用時間)       = 1.00 h  (elapsed time is 60 minutes)
    GPU-hours      (GPU時間)           = 2.50    (2 x 60 min + 1 x 30 min)
    Max concurrent (最大同時使用GPU数) = 3

[Rows with user ID "-"]
  GPUs on which no process ran at any time that day are listed, one row per
  model. These rows show that recording was running but the GPUs were idle.
  Their GPU-hours are 0.

[Empty values]
  Values that nvidia-smi does not report ([N/A]) are left empty.


--------------------------------------------------------------------------------
9. Reading the raw log (raw/YYYY-MM-DD.csv)
--------------------------------------------------------------------------------
Every minute, one row is written per "GPU x process on that GPU". GPUs with no
process get one row with the "user" column and later columns empty. These are
nvidia-smi values recorded as-is and are the source of the daily summary.

  Column              Meaning
  ------------------  ----------------------------------------------------
  timestamp           Time of record (minute resolution; seconds are 00)
  gpu_index           GPU index (as numbered by nvidia-smi)
  gpu_name            GPU model
  gpu_uuid            GPU UUID (identifies the physical card)
  gpu_util_pct        GPU utilization (%)
  gpu_temp_c          GPU temperature (C)
  gpu_mem_used_mib    VRAM used on the whole GPU (MiB)
  gpu_mem_total_mib   Total VRAM of the GPU (MiB)
  ecc_mode            ECC setting (Enabled / Disabled / [N/A])
  user                User running the process (empty = no process;
                      unknown = user could not be determined)
  pid                 Process ID
  process_name        Process name (commas in the name are replaced by ;)
  process_mem_mib     VRAM used by that process (MiB)

[GPUs with unified memory (GB10: NVIDIA DGX Spark, ASUS Ascent GX10, ...)]
  On machines where the CPU and GPU share memory, nvidia-smi does not report
  the memory used / total of the whole GPU ([N/A] or Not Supported; this is
  how NVIDIA designed it). Per-process GPU memory is still reported, so ngl
  fills the values in as follows:
    gpu_mem_used_mib  : sum of the GPU memory of the processes on that GPU
    gpu_mem_total_mib : total memory of the machine (shared with the CPU)
  Per-user VRAM in the daily summary is calculated from the per-process
  values, as on other GPUs.


--------------------------------------------------------------------------------
10. When a GPU counts as "in use"
--------------------------------------------------------------------------------
  - If a compute process of the user is present on a GPU at second 0 of a
    minute, that whole minute counts as "in use".
  - Utilization is not used for this decision. A GPU at 0% utilization still
    counts as in use if a process is present.
  - Only processes that nvidia-smi lists as compute processes are counted,
    i.e. programs using CUDA (PyTorch, TensorFlow, Jupyter kernels, inference
    servers, ...).
  - Screen rendering is not included in usage time.
      * Time a GPU spends only on rendering (Xorg, the desktop environment, web
        browsers, rendering-only 3D views using OpenGL, etc.) is not counted.
      * Programs that use both CUDA and rendering are counted.
      * GPU-wide utilization and VRAM values include rendering load, so on a
        GPU with a monitor attached the raw log may show a few % utilization
        while usage time is 0 (this is normal).
  - Jobs shorter than one minute may not be recorded.

[Common causes of over-counting and how to avoid them]
  - A program allocates a context (CUDA context) on GPUs it does not use.
    -> Specify the GPUs when launching: e.g. CUDA_VISIBLE_DEVICES=0 python train.py
  - A finished Jupyter kernel keeps holding the GPU.
    -> Shut down kernels you no longer use.
  - Inference servers such as Ollama keep the model on the GPU for a while
    after the last request (5 minutes by default), and that time counts as in
    use. Their usage is recorded under the server's user (e.g. ollama).


--------------------------------------------------------------------------------
11. Settings
--------------------------------------------------------------------------------
Edit the "settings" part at the top of the script before installing.

  KEEP_RAW_DAYS=0     Days to keep raw logs after the day is summarized
                      0 = delete right after summarizing (default)
                      7 = keep 7 days
  ARCHIVE_DAILY=0     1 = bundle a completed month's daily/YYYY-MM-DD.csv
                      files into one compressed file daily/YYYY-MM.tar.gz
                      (default 0 = do not bundle)
  ARCHIVE_KEEP=0      Number of monthly bundles to keep
                      0 = keep all (default)
                      12 = keep the newest 12 months, delete older ones

  - "show" also reads months stored in the compressed bundles.
  - A bundle is replaced only after the new one has been checked. If an
    existing bundle cannot be read, that month is not bundled, an error is
    shown, and both the daily files and the bundle are kept as they are.
  - If a raw log turns up for an already bundled month (e.g. a clock error),
    that day is summarized and added to the bundle before the raw log is
    deleted.
  - Daily summaries of months deleted by ARCHIVE_KEEP are lost (the simple log
    rows remain). Any raw logs left for those months are deleted as well.


--------------------------------------------------------------------------------
12. Updating and uninstalling
--------------------------------------------------------------------------------
[Update] As when installing, download the new ngl and then install it:
    curl -fsSLO https://raw.githubusercontent.com/hirokawayuichi/nvidia-gpu-logger/main/ngl
    sudo bash ngl install
  - Existing logs are kept.
  - If an update changes the output file format, existing files are not
    converted automatically. Move them elsewhere before updating.

[Uninstall]
    ngl uninstall
  - Recording stops, and the ngl command and the systemd settings are
    removed.
  - Recorded logs are not deleted.

[Uninstall and delete the logs (distclean)]
    ngl distclean
  If ngl has already been uninstalled, run it from the downloaded folder:
    sudo bash ngl distclean

  It shows the log folder and its size, then asks (in Japanese) whether to
  delete the logs ("ログを削除しますか？ [y/N]"):
  - y             : uninstall and delete the logs
  - N or Enter    : uninstall only; the logs are kept
  - It uninstalls either way.
  - If there is no terminal to answer on, the logs are always kept.
  - Deleted logs cannot be restored. Copy the summaries you need (daily and
    the simple log) to another place first.
  - Only what this tool created (raw, daily, gpu_monthly_summary.csv, ...)
    is deleted. Other files in the folder, and the folder itself, are kept
    (the folder is deleted only if it becomes empty).
  - Nothing is deleted in a folder that has no logs of this tool.

[Removing without the script]
  If the installed ngl (/usr/local/bin/ngl) is there, "ngl uninstall" and
  "ngl distclean" work even if you deleted the downloaded file. If ngl is
  gone too (e.g. after uninstall), download ngl again from GitHub and run
  "sudo bash ngl distclean", or remove everything by hand:
    sudo systemctl disable --now nvidia-gpu-logger
    sudo rm -f /etc/systemd/system/nvidia-gpu-logger.service /usr/local/bin/ngl
    sudo systemctl daemon-reload
    sudo rm -rf /var/log/NVIDIA-GPU-LOGGER        (only to delete the logs too)
  Note: if only /usr/local/bin/ngl is deleted by hand, the daemon cannot run
  and keeps restarting. To stop it, also remove the service as shown above.


--------------------------------------------------------------------------------
13. Troubleshooting
--------------------------------------------------------------------------------
  Raw log is not growing
    -> Check status: systemctl status nvidia-gpu-logger
    -> Check errors: journalctl -u nvidia-gpu-logger -n 50

  "nvidia-smi の実行に失敗しました" (nvidia-smi failed)
    -> Run nvidia-smi by itself to check it works (possible driver problem)

  "ngl: command not found"
    -> Right after installation, run "hash -r" or open a new terminal.
    -> If it appears with "sudo ngl", type "ngl ..." without sudo
       (see "Commands that need root" in section 5).

  "flock コマンドが見つかりません" (flock not found)
    -> flock is part of the util-linux package, which is normally
       installed. If it is missing, install it:
       Ubuntu: sudo apt install util-linux
       Rocky Linux: sudo dnf install util-linux

  "root 権限が必要です（sudo が見つかりません）" (root needed, sudo not found)
    -> sudo is not available. Log in as root and run the command.

  The previous day's daily summary or the simple log is not updated
    -> Automatic summaries are made after the date changes.
    -> To summarize manually (today is also written, up to now):
       ngl summarize
    -> To only view on screen without writing: ngl show DATE

  Garbled characters in Excel
    -> Use Data -> From Text/CSV and choose UTF-8 as the encoding.


--------------------------------------------------------------------------------
14. Notes
--------------------------------------------------------------------------------
  - Resolution is one minute. Times are calculated as "number of records x
    1 minute".
  - Time when the server was down or recording was not running is not counted.
  - When several users share the same GPU at the same time, utilization and
    temperature are GPU-wide values, so each user gets the same values.
  - With the default setting, raw logs are deleted after summarizing, so for
    past days the daily summaries and the simple log are the records. Do not
    delete or edit them, and copy them to another location regularly.
