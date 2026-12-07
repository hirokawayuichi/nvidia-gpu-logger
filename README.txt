================================================================================
 nvidia-gpu-logger.bash  NVIDIA GPU Usage Logger  -  User Guide
 Version 1.1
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

  - Everything is in one shell script (nvidia-gpu-logger.bash). No Python or
    other extra software is needed.
  - NVIDIA GPUs only (uses nvidia-smi). GPUs from other vendors such as AMD are
    not supported. This is not an official NVIDIA tool.

The recording method is selected automatically by privilege level:
  Run as administrator (sudo)  -> runs as a systemd daemon (recommended)
  Run as a regular user        -> registered in crontab, runs every minute


--------------------------------------------------------------------------------
2. Requirements
--------------------------------------------------------------------------------
  - OS           : Common Linux distributions (Ubuntu, Rocky Linux, RHEL, ...)
  - Required     : bash, awk (gawk or mawk), coreutils, tar, gzip,
                   nvidia-smi (included with the NVIDIA driver)
                   These are normally installed by default.
  - Admin mode   : systemd
  - User mode    : cron (the crontab command must be allowed)
  - The script requires bash. If run with sh (sh nvidia-gpu-logger.bash), it
    prints an error and stops.


--------------------------------------------------------------------------------
3. Installation
--------------------------------------------------------------------------------
To change the settings (section 11), edit the top of the script before
installing.

[With administrator privileges (recommended)]
    sudo bash nvidia-gpu-logger.bash install

  - The script is copied to /opt/nvidia-gpu-logger/.
  - It is registered and started as the systemd service "nvidia-gpu-logger".
  - Recording resumes automatically after a reboot.
  - Logs are stored in /var/log/nvidia-gpu-usage/.
  - Usage by all users on the machine is recorded.

[Without administrator privileges]
    bash nvidia-gpu-logger.bash install

  - The script is copied to ~/.local/share/nvidia-gpu-logger/.
  - Two entries are added to your crontab: recording every minute and the
    daily summary at 00:10. (Your existing crontab entries are kept.)
  - Recording continues while you are logged out and after a reboot.
  - Logs are stored in ~/nvidia-gpu-usage/.
  - Installation fails if crontab is not allowed on the system. In that case,
    ask your administrator to install in admin mode.

Note: If several people install the tool separately on the same machine,
duplicate records are produced. Ideally, an administrator installs it once.


--------------------------------------------------------------------------------
4. Verifying operation
--------------------------------------------------------------------------------
One or two minutes after installation, check that records are being added.
(For user mode, replace /var/log/nvidia-gpu-usage with ~/nvidia-gpu-usage.)

  Show the last lines of today's raw log:
    tail /var/log/nvidia-gpu-usage/raw/$(date +%F).csv

  Service status (admin mode):
    systemctl status nvidia-gpu-logger

  Today's summary so far:
    bash nvidia-gpu-logger.bash show $(date +%F)

  While someone else is using a GPU, check the "user" column of the raw log
  to confirm that other users' processes are recorded (especially in user
  mode).


--------------------------------------------------------------------------------
5. Commands
--------------------------------------------------------------------------------
  bash nvidia-gpu-logger.bash install            Install (method chosen by privilege)
  bash nvidia-gpu-logger.bash uninstall          Stop and remove recording (logs kept)
  bash nvidia-gpu-logger.bash                    Print GPU-hours from the start of
                                                 recording up to now (same as show)
  bash nvidia-gpu-logger.bash show               Print GPU-hours from the start of
                                                 recording up to now
  bash nvidia-gpu-logger.bash show DATE          Print one day (today: up to now)
  bash nvidia-gpu-logger.bash show FROM TO       Print GPU-hours for a period
  bash nvidia-gpu-logger.bash summarize          Write the daily summaries and the
                                                 simple log (today and this month
                                                 are written up to now as partial)
  bash nvidia-gpu-logger.bash sample             Record once now (normally automatic)
  bash nvidia-gpu-logger.bash version            Show the version
  bash nvidia-gpu-logger.bash help               Show usage

  Dates use the format YYYY-MM-DD (e.g. 2026-12-07).

[show vs. summarize]
  show      : only prints to the screen; no files are changed.
  summarize : writes the daily summaries (daily) and the simple log. The
              previous day is summarized automatically every day, so you
              normally do not need to run it. When run manually, today and the
              current month are also written up to now (replaced with the
              latest values at the next summary). In admin mode, run it with
              sudo.

[show output]
  One line for the given period, in the same format as the simple log
  (section 7):
    period start,period end,total GPU-hours,GPU-hours per GPU (one column each)
  For a per-user breakdown, utilization, etc., see the daily summary files.

  Example: summary for December 2026
    bash nvidia-gpu-logger.bash show 2026-12-01 2026-12-31

  After installation you can also use the installed copy:
    Admin mode : /opt/nvidia-gpu-logger/nvidia-gpu-logger.bash
    User mode  : ~/.local/share/nvidia-gpu-logger/nvidia-gpu-logger.bash
  When a regular user runs "show" and has no personal log directory
  (~/nvidia-gpu-usage), the admin-mode logs (/var/log/nvidia-gpu-usage) are
  read. To choose a directory explicitly:
    GPU_LOG_DIR=/path/to/dir bash nvidia-gpu-logger.bash show ...


--------------------------------------------------------------------------------
6. Output files
--------------------------------------------------------------------------------
Location: /var/log/nvidia-gpu-usage/ (admin mode), ~/nvidia-gpu-usage/ (user mode)

  gpu_monthly_summary.csv   Simple log, one row per month (section 7)
  daily/YYYY-MM-DD.csv      Daily summary, one file per day (section 8)
  daily/YYYY-MM.tar.gz      Compressed bundle of a completed month's daily
                            summaries (only if ARCHIVE_DAILY=1; section 11)
  raw/YYYY-MM-DD.csv        Raw log, one file per day (section 9)
  cron.log                  Error log in user mode
  raw/.lock, .summary.lock  Lock files preventing concurrent writes
                            (empty; do not delete)

  - Summary timing: the previous day is summarized right after midnight in
    admin mode and at 00:10 in user mode. Days missed because the machine was
    off are summarized at the next run.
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
  - Daily summaries of months deleted by ARCHIVE_KEEP are lost (the simple log
    rows remain). Any raw logs left for those months are deleted as well.


--------------------------------------------------------------------------------
12. Updating and uninstalling
--------------------------------------------------------------------------------
[Update] Run the install command again with the new nvidia-gpu-logger.bash:
    sudo bash nvidia-gpu-logger.bash install     (user mode: without sudo)
  - Existing logs are kept.
  - If an update changes the output file format, existing files are not
    converted automatically. Move them elsewhere before updating.

[Uninstall] Run with the same privileges used for installation:
    sudo bash /opt/nvidia-gpu-logger/nvidia-gpu-logger.bash uninstall        (admin)
    bash ~/.local/share/nvidia-gpu-logger/nvidia-gpu-logger.bash uninstall   (user)
  - Recording stops, and the script and its settings are removed.
  - Recorded logs are not deleted. Delete them manually if no longer needed.


--------------------------------------------------------------------------------
13. Troubleshooting
--------------------------------------------------------------------------------
  Raw log is not growing (admin mode)
    -> Check status: systemctl status nvidia-gpu-logger
    -> Check errors: journalctl -u nvidia-gpu-logger -n 50

  Raw log is not growing (user mode)
    -> Check that crontab -l shows lines ending with "# nvidia-gpu-logger"
    -> Check ~/nvidia-gpu-usage/cron.log for errors

  "nvidia-smi の実行に失敗しました" (nvidia-smi failed)
    -> Run nvidia-smi by itself to check it works (possible driver problem)

  "crontab に登録できません" (cannot register in crontab)
    -> crontab is not allowed for your account. Ask your administrator to
       install in admin mode.

  Other users' usage is not recorded / user shows "unknown"
    -> In user mode, system settings (such as /proc hidepid) may hide other
       users' processes. Use admin mode.

  The previous day's daily summary or the simple log is not updated
    -> Automatic summaries are made after the date changes.
    -> To summarize manually (today is also written, up to now):
       sudo bash nvidia-gpu-logger.bash summarize
    -> To only view on screen without writing: bash nvidia-gpu-logger.bash show DATE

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
