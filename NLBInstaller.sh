#!/bin/bash
# Тихий запуск неинтерактивной операции. INSTALL_VERBOSE=1 — полный вывод.
# Рабочая команда остаётся на переднем плане; отдельный процесс только рисует спиннер.
run_with_progress() (
    trap - EXIT ERR
    progress_label=$1; shift
    progress_start=$SECONDS
    progress_log=''
    progress_pid=''
    progress_finish() {
        progress_rc=$?
        trap - EXIT INT TERM HUP
        if [[ -n $progress_pid ]]; then
            kill "$progress_pid" 2>/dev/null || :
            wait "$progress_pid" 2>/dev/null || :
            printf '\r\033[K'
        fi
        if ((progress_rc == 0)); then
            printf '[OK] %s (%s с)\n' "$progress_label" "$((SECONDS-progress_start))"
        else
            printf '[ERROR] %s (код %s)\n' "$progress_label" "$progress_rc" >&2
            [[ -z $progress_log ]] || cat -- "$progress_log" >&2 || :
        fi
        [[ -z $progress_log ]] || rm -f -- "$progress_log" || :
        exit "$progress_rc"
    }
    trap progress_finish EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    trap 'exit 129' HUP
    if [[ ${INSTALL_VERBOSE:-0} == 1 || ${SNOWY_INSTALL_VERBOSE:-0} == 1 ]] || ! progress_log=$(mktemp "${TMPDIR:-/tmp}/installer-progress.XXXXXXXX"); then
        printf '[INFO] %s...\n' "$progress_label"
        "$@" || exit "$?"
        exit 0
    fi
    if [[ -t 1 && ${TERM:-dumb} != dumb && -z ${NO_COLOR+x} ]]; then
        progress_parent=$BASHPID
        (
            trap - EXIT ERR
            trap 'exit 0' INT TERM HUP
            frames=('⠋' '⠙' '⠹' '⠸' '⠼' '⠴' '⠦' '⠧' '⠇' '⠏')
            i=0
            while kill -0 "$progress_parent" 2>/dev/null; do
                elapsed=$((SECONDS-progress_start))
                printf '\r\033[K\033[0;36m%s\033[0m %s [%02d:%02d]' "${frames[i]}" "$progress_label" "$((elapsed/60))" "$((elapsed%60))"
                i=$(((i+1)%${#frames[@]}))
                sleep 0.12
            done
        ) &
        progress_pid=$!
    else
        printf '[INFO] %s...\n' "$progress_label"
    fi
    "$@" > "$progress_log" 2>&1 || exit "$?"
    exit 0
)

# Главное меню: только при интерактивном запуске без аргументов.
if [[ $# == 0 && -t 0 ]]; then
    if [[ -t 1 && ${TERM:-dumb} != dumb && -z ${NO_COLOR+x} ]]; then
        printf '\033[1;36m%s\n%s\033[0m\n%s\n\033[1;36m%s\033[0m\n\n' '━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━' 'NLBInstaller' 'Фильтрация немобильных подключений' '━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━'
    else
        printf '%s\n' '━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━' 'NLBInstaller' 'Фильтрация немобильных подключений' '━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━' ''
    fi
    printf '%s\n' '  1. Установить / обновить' '  2. Удалить' '  0. Выход'
    read -r -p 'Выберите действие [0–2]: ' _ui_action || exit 1
    case "$_ui_action" in 1) ;; 2) set -- --uninstall ;; 0) exit 0 ;; *) printf '[ERROR] Неверный выбор.\n' >&2; exit 2 ;; esac
    unset _ui_action
fi
# Стили и цвета
BOLD='\033[1m'
B_CYAN='\033[1;36m'
B_GREEN='\033[1;32m'
B_YELLOW='\033[1;33m'
B_RED='\033[1;31m'
NC='\033[0m'
if [[ ! -t 1 || ${TERM:-dumb} == dumb || -n ${NO_COLOR+x} ]]; then
    BOLD=''; B_CYAN=''; B_GREEN=''; B_YELLOW=''; B_RED=''; NC=''
fi

if [ "$EUID" -ne 0 ]; then
    echo -e "${B_RED}Ошибка: Запустите от имени root.${NC}"
    exit 1
fi

export LC_ALL=C
umask 077
set -o pipefail
for cmd in flock mktemp install stat cp mv awk grep sed systemctl; do command -v "$cmd" >/dev/null || { echo "Не найдена команда $cmd" >&2; exit 1; }; done
validate_config() {
    local k v min max
    for k in BAN_TTL OK_TTL ERR_TTL PROXYCHECK_DAILY_LIMIT IPAPI_MIN_INTERVAL MAX_PENDING WL_INTERVAL CONNTRACK_INTERVAL; do
        v=${!k}
        case "$k" in
            BAN_TTL|OK_TTL|ERR_TTL) min=1; max=2147483 ;;
            PROXYCHECK_DAILY_LIMIT) min=1; max=1000000 ;;
            IPAPI_MIN_INTERVAL) min=2; max=3600 ;;
            MAX_PENDING) min=1; max=1000000 ;;
            *) min=60; max=31536000 ;;
        esac
        [[ $v =~ ^[1-9][0-9]{0,8}$ ]] && ((v>=min && v<=max)) || { printf 'Некорректный параметр %s\n' "$k" >&2; return 1; }
    done
    [[ $MODE == iptables || $MODE == ufw ]] && [[ $SOURCE_MODE == xray || $SOURCE_MODE == conntrack ]] || return 1
    [[ $LOG_FILE == /* && $LOG_FILE != *$'\n'* ]] || return 1
    for v in "$API_KEY" "$IPAPI_KEY" "$PROXY"; do
        [[ $v != *[[:cntrl:]]* ]] || return 1
    done
}
atomic_write() { # src dest mode
    local src=$1 dest=$2 mode=$3 tmp
    [ ! -L "$dest" ] && { [ ! -e "$dest" ] || { [ -f "$dest" ] && [ "$(stat -c %h -- "$dest")" = 1 ]; }; } || return 1
    tmp=$(mktemp "${dest}.tmp.XXXXXXXX") || return 1
    if ! install -m "$mode" -- "$src" "$tmp" || ! mv -fT -- "$tmp" "$dest"; then rm -f -- "$tmp"; return 1; fi
}
iptables() { command iptables -w 10 "$@"; }
ip6tables() { command ip6tables -w 10 "$@"; }

# Экран установки.
if [[ -t 1 && ${TERM:-dumb} != dumb && -z ${NO_COLOR+x} ]]; then
    printf '\033[1;36m%s\n%s\033[0m\n%s\n\033[1;36m%s\033[0m\n\n' '━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━' 'NLBInstaller' 'Фильтрация немобильных подключений' '━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━'
else
    printf '%s\n' '━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━' 'NLBInstaller' 'Фильтрация немобильных подключений' '━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━' ''
fi
S="/usr/local/bin/update-nlb.sh"
CONF_DIR="/etc/nlb"
CONF="$CONF_DIR/nlb.conf"
STATE_DIR="/var/lib/nlb"
WHITELIST_TARGET="/usr/local/etc/nlb_whitelist.txt"
OLD_REASSESSED="/usr/local/etc/nlb_reassessed.list"
BACKUP_DIR=""
CRON_SCHEDULE="*/2 * * * *"
BAN4="nlb_ban_v4"
BAN6="nlb_ban_v6"


# Общая блокировка со старым и новым updater. Удерживается до конца установки.
[[ ! -L /var/lock/update-nlb.lock && ( ! -e /var/lock/update-nlb.lock || ( -f /var/lock/update-nlb.lock && $(stat -c '%u:%h' /var/lock/update-nlb.lock) == 0:1 ) ) ]] || { echo '[ERROR] Небезопасный lock-файл' >&2; exit 1; }
exec 200>>/var/lock/update-nlb.lock || exit 1
flock -w 120 200 || { echo "NLB уже выполняется" >&2; exit 1; }
export NLB_INSTALL_LOCK=1
WORK_DIR=$(mktemp -d) || exit 1
IMPORT_FILE="$WORK_DIR/import"
: > "$IMPORT_FILE"
trap 'rm -rf -- "$WORK_DIR"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

if [[ ${1:-} == --uninstall ]]; then
    [[ $# == 1 ]] || exit 2
    python3 -c "$(cat <<'NLB_UNINSTALL_PY'
import os, re, shlex, stat, subprocess, tempfile, shutil, sys, signal
from pathlib import Path
os.umask(0o077)
def interrupted(signum,frame): raise KeyboardInterrupt(f'Сигнал {signum}')
signal.signal(signal.SIGTERM,interrupted)
P=Path
UP=P('/usr/local/bin/update-nlb.sh')
D=P('/etc/nlb')
STATE=P('/var/lib/nlb')
U=P('/etc/systemd/system')
UNITS=['nlb-update.service','nlb-ipset.service']
SETS={f'nlb_{kind}_v{v}' for kind in ('ban','ok','wl','seen') for v in (4,6)}
def run(*a,data=None,check=True):
    p=subprocess.run(a,input=data,text=True,capture_output=True,timeout=180,env={**os.environ,'LC_ALL':'C'})
    if check and p.returncode: raise RuntimeError(f'{a[0]} {a[1:]}: {p.stderr.strip()}')
    return p
def safe(p):
    for d in p.parents:
        if d.is_symlink() or d.exists() and (not d.is_dir() or d.stat().st_uid or d.stat().st_mode & 0o022):
            raise RuntimeError(f'Небезопасный каталог {d}')
    if p.is_symlink() or p.exists() and (not p.is_file() or p.stat().st_uid or p.stat().st_nlink!=1 or p.stat().st_mode&0o022):
        raise RuntimeError(f'Небезопасный файл {p}')
    return p
def tree(p,remove=False):
    if p.is_symlink(): raise RuntimeError(f'Ссылка {p}')
    if not p.exists(): return
    if not p.is_dir() or p.stat().st_uid or p.stat().st_mode&0o022: raise RuntimeError(f'Небезопасный каталог {p}')
    mounts={P(re.sub(r'\\([0-7]{3})',lambda m:chr(int(m[1],8)),row.split()[4])) for row in P('/proc/self/mountinfo').read_text().splitlines()}
    for d in mounts:
        if d==p or p in d.parents: raise RuntimeError(f'Точка монтирования {d}')
    if remove: shutil.rmtree(p)
def atomic(p,data,mode):
    safe(p)
    fd,tmp=tempfile.mkstemp(dir=p.parent,prefix='.nlb-uninstall.')
    try:
        with os.fdopen(fd,'wb') as f:
            os.fchmod(f.fileno(),mode); f.write(data); f.flush(); os.fsync(f.fileno())
        safe(p); os.replace(tmp,p)
    finally:
        if os.path.exists(tmp): os.unlink(tmp)
def cron():
    p=run('crontab','-l',check=False)
    if p.returncode and 'no crontab' not in p.stderr.lower(): raise RuntimeError('Не удалось прочитать crontab')
    return None if p.returncode else p.stdout
def relevant(a):
    return bool(SETS.intersection(a) or {'NLB-Filter','NLB-Block','4e4c422d426c6f636b'}.intersection(a))
def known(v,table,a):
    ban,wl,ok,seen=[f'nlb_{k}_v{v}' for k in ('ban','wl','ok','seen')]
    h='ufw-before' if v==4 else 'ufw6-before'
    if len(a)<3 or a[0]!='-A': return False
    chain=a[1]; rule=a[2:]
    drop=['-m','set','--match-set',ban,'src']
    white=['-m','set','!','--match-set',wl,'src']
    if table=='raw' and chain=='PREROUTING':
        return rule in (drop+['-j','DROP'],drop+white+['-j','DROP'])
    if table=='filter' and chain in ('INPUT','FORWARD',h+'-input',h+'-forward'):
        forward=chain in ('FORWARD',h+'-forward')
        opts=[['--ctdir','ORIGINAL','--ctstate','DNAT'],['--ctstate','DNAT','--ctdir','ORIGINAL']] if forward else [['--ctdir','ORIGINAL']]
        return any(rule==['-m','conntrack']+opt+drop+white+tail for opt in opts for tail in (['-j','DROP'],['-m','comment','--comment','NLB-Filter','-j','DROP']))
    if table=='mangle' and chain=='PREROUTING':
        return any(rule==['-m','conntrack']+opt+sum((['-m','set','!','--match-set',x,'src'] for x in (ban,wl,ok,seen)),[])+['-j','SET','--add-set',seen,'src'] for opt in (['--ctstate','NEW','--ctdir','ORIGINAL'],['--ctdir','ORIGINAL','--ctstate','NEW']))
    return False
def parse_rule(line):
    return shlex.split(line)
def clean(v,text):
    out=[]; block=None; table=None; saved=[]; start_table=None
    for line in text.splitlines(keepends=True):
        t=line.strip()
        m=re.fullmatch(r'# --- (NLB-IPSet|NLB-Source): (begin|end) ---',t)
        if m:
            name,edge=m.groups()
            if edge=='begin':
                if block: raise RuntimeError('Вложенный маркер NLB')
                block=name; saved=[]; start_table=table
            else:
                if block!=name: raise RuntimeError('Некорректный маркер NLB')
                structural=[x for x in saved if x and not x.startswith('-A ')]
                if structural and not (name=='NLB-Source' and start_table is None and structural==['*mangle',':PREROUTING ACCEPT [0:0]','COMMIT']):
                    raise RuntimeError('Посторонние строки в блоке NLB')
                if table!=start_table: raise RuntimeError('Незакрытая таблица NLB')
                block=None
            continue
        if t.startswith('*'):
            if table is not None: raise RuntimeError('Вложенная таблица')
            table=t[1:]
        if t.startswith('-A '):
            a=parse_rule(t)
            if relevant(a):
                if not known(v,table,a): raise RuntimeError(f'Неоднозначное правило: {t}')
                if block:
                    expected_table='filter' if block=='NLB-IPSet' else 'mangle'
                    if table!=expected_table: raise RuntimeError(f'Правило не соответствует блоку {block}: {t}')
                    saved.append(t)
                continue
        elif t and not t.startswith('#') and relevant(t.split()):
            raise RuntimeError(f'Неоднозначная ссылка: {t}')
        if block:
            if t.startswith('-A '): raise RuntimeError(f'Постороннее правило в блоке {block}: {t}')
            if t: saved.append(t)
        else: out.append(line)
        if t=='COMMIT':
            if table is None: raise RuntimeError('COMMIT без таблицы')
            table=None
    if block or table is not None: raise RuntimeError('Незакрытый блок/таблица')
    return ''.join(out)
def live():
    out={}
    for v,cmd in ((4,'iptables'),(6,'ip6tables')):
        for table in ('raw','mangle','filter','nat','security'):
            p=run(cmd,'-w','10','-t',table,'-S',check=False)
            if p.returncode:
                if table=='security' and "Table does not exist" in p.stderr: continue
                raise RuntimeError(f'Не удалось проверить {cmd}/{table}: {p.stderr}')
            positions={}; rows=[]
            for line in p.stdout.splitlines():
                a=parse_rule(line)
                if a[:1]!=['-A']: continue
                c=a[1]; positions[c]=positions.get(c,0)+1
                if relevant(a):
                    if not known(v,table,a): raise RuntimeError(f'Сторонняя ссылка: {line}')
                    rows.append((c,positions[c],a[2:]))
            if rows: out[v,table]=rows
    return out
def rules(v,t,rows,remove):
    cmd='iptables-restore' if v==4 else 'ip6tables-restore'
    lines=['*'+t]
    for c,pos,a in rows:
        lines.append(('-D '+c if remove else f'-I {c} {pos}')+' '+shlex.join(a))
    lines.append('COMMIT')
    data='\n'.join(lines)+'\n'
    run(cmd,'-w','10','--noflush','--test',data=data)
    run(cmd,'-w','10','--noflush',data=data)
def main():
    if safe(UP).exists() and 'NLB-Filter' not in UP.read_text():
        raise RuntimeError('Не подтверждена принадлежность обновлятора NLB; сначала обновите её.')
    tree(D); tree(STATE)
    paths=[UP,D/'nlb.conf',P('/usr/local/etc/nlb_whitelist.txt'),P('/usr/local/etc/nlb_whitelist.local.txt'),P('/usr/local/etc/nlb_reassessed.list'),P('/etc/logrotate.d/nlb')]
    units=[]
    for u in UNITS:
        p=safe(U/u)
        fragment=run('systemctl','show','-p','FragmentPath','--value',u,check=False).stdout.strip()
        drops=run('systemctl','show','-p','DropInPaths','--value',u,check=False).stdout.strip()
        if drops or fragment and fragment!=str(p): raise RuntimeError(f'Сторонняя служба {u}')
        if p.exists():
            expected='ExecStart='+str(UP)+(' restore' if u=='nlb-ipset.service' else '')
            if expected not in p.read_text().splitlines() and expected+' update' not in p.read_text().splitlines(): raise RuntimeError(f'Не подтверждена служба {u}')
            paths.append(p); units.append(u)
    changes={}
    for v in (4,6):
        cmd='iptables-restore' if v==4 else 'ip6tables-restore'
        for p,is_ufw in ((P('/etc/ufw/before.rules' if v==4 else '/etc/ufw/before6.rules'),True),(P(f'/etc/iptables/rules.v{v}'),False)):
            if safe(p).exists():
                old=p.read_text(); new=clean(v,old)
                if old!=new:
                    run(cmd,'-w','10','--test',*(('--noflush',) if is_ufw else ()),data=new); changes[p]=new.encode()
    for p in map(P,('/etc/ufw/user.rules','/etc/ufw/user6.rules','/etc/ufw/after.rules','/etc/ufw/after6.rules','/etc/iptables/ipsets')):
        if safe(p).exists():
            for line in p.read_text().splitlines():
                if not line.lstrip().startswith('#') and any(re.search(r'(?<![\w-])'+re.escape(x)+r'(?![\w-])',line) for x in (*SETS,'NLB-Block','4e4c422d426c6f636b','NLB-Filter')):
                    raise RuntimeError(f'Неоднозначная ссылка в {p}')
    oldcron=cron(); lines=[]
    known_cron=f'*/2 * * * * {UP} >> /var/log/nlb_update.log 2>&1'
    for l in (oldcron or '').splitlines():
        if l.lstrip().startswith('#') or str(UP) not in l: lines.append(l)
        elif l.strip()!=known_cron: raise RuntimeError('Нестандартное задание NLB')
    newcron='\n'.join(lines)+('\n' if lines else '')
    oldrules=live()
    setnames=set(run('ipset','list','-n').stdout.splitlines()) & SETS
    saves={n:run('ipset','save',n).stdout for n in setnames}
    snapshots={p:(p.read_bytes(),stat.S_IMODE(p.stat().st_mode)) for p in set(paths)|set(changes) if safe(p).exists()}
    enabled={u:run('systemctl','is-enabled','--quiet',u,check=False).returncode==0 for u in units}
    active={u:run('systemctl','is-active','--quiet',u,check=False).returncode==0 for u in units}
    logs=[]
    for name in ('nlb_update.log','nlb_decisions.log'):
        for p in [P('/var/log')/name,*P('/var/log').glob(name+'.*')]:
            if p.name==name or re.fullmatch(re.escape(name)+r'\.[0-9]+(?:\.gz)?',p.name):
                if safe(p).exists(): logs.append(p)
    print('[INFO] Удаляются правила, ipset, службы, cron, локальный whitelist, ключи API, журналы и все копии NLB. Xray и общий firewall сохраняются.')
    if input('Подтвердите удаление [y/N]: ').strip().lower()!='y': return
    D.mkdir(mode=0o700,exist_ok=True); tree(D)
    root=D/'backup'; root.mkdir(mode=0o700,exist_ok=True); tree(root)
    backup=P(tempfile.mkdtemp(prefix='uninstall.',dir=root))
    for p,(data,mode) in snapshots.items(): (backup/str(p).replace('/','_')).write_bytes(data)
    (backup/'crontab').write_text(oldcron or '')
    (backup/'ipset.save').write_text(''.join(saves.values()))
    for v in (4,6): (backup/f'iptables-v{v}.save').write_text(run('iptables-save' if v==4 else 'ip6tables-save').stdout)
    run('sync','-f',str(backup))
    changed=[]; applied=[]; destroyed=[]; cron_changed=False
    try:
        for u in units: run('systemctl','stop',u); run('systemctl','disable',u)
        if cron()!=oldcron: raise RuntimeError('Crontab изменился параллельно')
        if newcron!=(oldcron or ''):
            cron_changed=True; run('crontab','-',data=newcron)
            if (cron() or '')!=newcron: raise RuntimeError('Cron не подтверждён')
        for p,new in changes.items():
            if safe(p).read_bytes()!=snapshots[p][0]: raise RuntimeError(f'Изменился {p}')
            changed.append(p); atomic(p,new,snapshots[p][1])
        if live()!=oldrules: raise RuntimeError('Правила изменились параллельно')
        for (v,t),rows in oldrules.items():
            rules(v,t,rows,True); applied.append((v,t,rows))
        if live(): raise RuntimeError('Остались правила NLB')
        for n in saves:
            if not re.search(r'^References:\s*0\s*$',run('ipset','list','-t',n).stdout,re.M): raise RuntimeError(f'Сторонняя ссылка на {n}')
        for n in saves: run('ipset','destroy',n); destroyed.append(n)
        for p in paths:
            if p in snapshots:
                if safe(p).read_bytes()!=snapshots[p][0]: raise RuntimeError(f'Изменился {p}')
                p.unlink(); changed.append(p)
        run('systemctl','daemon-reload')
        if live() or SETS.intersection(run('ipset','list','-n').stdout.splitlines()): raise RuntimeError('Остатки правил/наборов')
        if any(run('systemctl','is-active','--quiet',u,check=False).returncode==0 or run('systemctl','is-enabled','--quiet',u,check=False).returncode==0 for u in units): raise RuntimeError('Остались службы')
    except BaseException:
        def attempt(f):
            try: f()
            except Exception as e: print('[ERROR] Откат:',e,file=sys.stderr)
        for n in destroyed: attempt(lambda n=n:run('ipset','restore',data=saves[n]))
        for p in reversed(changed): attempt(lambda p=p:atomic(p,*snapshots[p]))
        for v,t,rows in applied: attempt(lambda v=v,t=t,rows=rows:rules(v,t,rows,False))
        if cron_changed and (cron() or '')==newcron: attempt(lambda:run('crontab','-',data=oldcron or ''))
        attempt(lambda:run('systemctl','daemon-reload'))
        for u in units:
            if enabled[u]: attempt(lambda u=u:run('systemctl','enable',u))
            if active[u]: attempt(lambda u=u:run('systemctl','start','--no-block',u))
        print(f'[WARN] Копия: {backup}',file=sys.stderr); raise
    for p in logs: safe(p).unlink(missing_ok=True)
    tree(STATE,True); tree(D,True)
    print('[OK] NLB и собственные данные удалены.')
try:
    main()
except (Exception,KeyboardInterrupt) as e:
    print('[ERROR]',e,file=sys.stderr); sys.exit(1)

NLB_UNINSTALL_PY
)"
    exit $?
fi
[[ $# == 0 ]] || { echo 'Использование: NLBInstaller.sh [--uninstall]' >&2; exit 2; }

# ------------------------------------------------------------------
# mask_key <key> — маскирует значение ключа для безопасного вывода в терминал
# ------------------------------------------------------------------
mask_key() {
    local key="$1"
    local len=${#key}
    if [ "$len" -le 8 ]; then
        echo "****"
    else
        echo "${key:0:4}...${key: -4}"
    fi
}

# ------------------------------------------------------------------
# Обнаружение существующей установки: берём ключи, прокси и режим
# из нового конфига или из старого update-nlb.sh (старый формат).
# ------------------------------------------------------------------
EXISTING_API_KEY=""
EXISTING_IPAPI_KEY=""
EXISTING_PROXY=""
EXISTING_MODE=""
EXISTING_SOURCE_MODE=""
LEGACY=0
if [ -f "$CONF" ]; then
    echo -e "${B_CYAN}[INFO]${NC} Обнаружена установка NLB на ipset ($CONF)."
    # shellcheck source=/dev/null
    [ ! -L "$CONF" ] && [ "$(stat -c %u "$CONF")" = 0 ] && [[ $(stat -c %a "$CONF") =~ ^[0-7]00$ ]] || { echo "Небезопасный конфиг $CONF" >&2; exit 1; }
    . "$CONF" || exit 1
    EXISTING_API_KEY="${API_KEY:-}"
    EXISTING_IPAPI_KEY="${IPAPI_KEY:-}"
    EXISTING_PROXY="${PROXY:-}"
    EXISTING_MODE="${MODE:-}"
    EXISTING_SOURCE_MODE="${SOURCE_MODE:-xray}"
    unset API_KEY IPAPI_KEY PROXY MODE SOURCE_MODE
elif [ -f "$S" ]; then
    LEGACY=1
    echo -e "${B_CYAN}[INFO]${NC} Обнаружена старая установка NLB без ipset ($S). Выполню миграцию."
    EXISTING_API_KEY=$(grep -oP '(?<=^API_KEY=")[^"]*' "$S" 2>/dev/null)
    EXISTING_IPAPI_KEY=$(grep -oP '(?<=^IPAPI_KEY=")[^"]*' "$S" 2>/dev/null)
    EXISTING_PROXY=$(grep -oP '(?<=^PROXY=")[^"]*' "$S" 2>/dev/null)
    EXISTING_MODE=$(grep -oP '(?<=^MODE=")[^"]*' "$S" 2>/dev/null)
    EXISTING_SOURCE_MODE="xray"
    OLD_LOG=$(grep -oP '(?<=^LOG_FILE=")[^"]*' "$S" 2>/dev/null)
    [ -n "$OLD_LOG" ] && LOG_FILE="$OLD_LOG"
fi

if [ -n "$EXISTING_API_KEY$EXISTING_IPAPI_KEY$EXISTING_PROXY$EXISTING_MODE$EXISTING_SOURCE_MODE" ]; then
    [ -n "$EXISTING_API_KEY" ] && echo -e "  Текущий ключ proxycheck.io: $(mask_key "$EXISTING_API_KEY")"
    [ -n "$EXISTING_IPAPI_KEY" ] && echo -e "  Текущий ключ ip-api.com:    $(mask_key "$EXISTING_IPAPI_KEY")"
    [ -n "$EXISTING_PROXY" ] && echo -e "  Текущий прокси:             $(mask_key "$EXISTING_PROXY")"
    [ -n "$EXISTING_MODE" ] && echo -e "  Текущий метод интеграции:   $EXISTING_MODE"
    [ -n "$EXISTING_SOURCE_MODE" ] && echo -e "  Текущий источник IP:       $EXISTING_SOURCE_MODE"
    echo -e "${B_YELLOW}При обновлении можно оставить значения без изменений (Enter) или задать новые.${NC}"
fi

# Значения, которые можно подстроить в $CONF вручную; при повторной установке сохраняются
BAN_TTL="${BAN_TTL:-604800}"
OK_TTL="${OK_TTL:-43200}"
ERR_TTL="${ERR_TTL:-600}"
PROXYCHECK_DAILY_LIMIT="${PROXYCHECK_DAILY_LIMIT:-1000}"
IPAPI_MIN_INTERVAL="${IPAPI_MIN_INTERVAL:-2}"
MAX_PENDING="${MAX_PENDING:-10000}"
WL_INTERVAL="${WL_INTERVAL:-3600}"
CONNTRACK_INTERVAL="${CONNTRACK_INTERVAL:-900}"
LOG_FILE="${LOG_FILE:-/usr/local/x-ui/access.log}"

# --- Запрос API Key для proxycheck.io (ввод скрыт) ---
echo -e "${B_CYAN}API Key от proxycheck.io (Enter — оставить текущий, '-' — очистить, иначе новый ключ):${NC}"
read -r -s -p "Ключ proxycheck.io: " API_KEY_INPUT; echo
if [ "$API_KEY_INPUT" = "-" ]; then
    API_KEY=""
else
    API_KEY="${API_KEY_INPUT:-$EXISTING_API_KEY}"
fi

# --- Запрос API Key для ip-api.com (опционально, для Pro-тарифа с HTTPS) ---
echo -e "${B_CYAN}API Key от ip-api.com Pro (Enter — оставить текущий, '-' — очистить, иначе новый ключ):${NC}"
read -r -s -p "Ключ ip-api.com: " IPAPI_KEY_INPUT; echo
if [ "$IPAPI_KEY_INPUT" = "-" ]; then
    IPAPI_KEY=""
else
    IPAPI_KEY="${IPAPI_KEY_INPUT:-$EXISTING_IPAPI_KEY}"
fi

# --- Запрос прокси для обхода блокировки proxycheck.io/ip-api.com/GitHub ---
# Поддерживаются схемы curl: socks5h://, socks5://, socks4://, http://, https://
echo -e "${B_CYAN}Прокси для запросов к proxycheck.io/ip-api.com/GitHub, например socks5h://user:pass@ip:port (Enter — оставить текущий, '-' — очистить, иначе новое значение):${NC}"
read -r -s -p "Прокси: " PROXY_INPUT; echo
if [ "$PROXY_INPUT" = "-" ]; then
    PROXY=""
else
    PROXY="${PROXY_INPUT:-$EXISTING_PROXY}"
fi

# -----------------------------

echo -e "\nВыберите вариант установки:"
echo -e "1) Xray access.log"
echo -e "2) conntrack"
if [ -n "$EXISTING_SOURCE_MODE" ]; then
    read -r -p "Ваш выбор [1-2] (Enter — оставить текущий: $EXISTING_SOURCE_MODE): " SOURCE_CHOICE
    if [ -z "$SOURCE_CHOICE" ]; then
        case "$EXISTING_SOURCE_MODE" in
            xray) SOURCE_CHOICE=1 ;;
            conntrack) SOURCE_CHOICE=2 ;;
        esac
    fi
else
    read -r -p "Ваш выбор [1-2]: " SOURCE_CHOICE
fi

case "$SOURCE_CHOICE" in
    1) SOURCE_MODE="xray" ;;
    2) SOURCE_MODE="conntrack" ;;
    *) echo "Неверный выбор. Выход."; exit 1 ;;
esac

printf '\nОбласть блокировки: входящий IPv4/IPv6 и DNAT\n\n  1. UFW\n  2. iptables (FILTER)\n\n'
if [ -n "$EXISTING_MODE" ]; then
    read -r -p "Выберите файрвол [1–2, Enter = $([ "$EXISTING_MODE" = ufw ] && printf 1 || printf 2)]: " FW_CHOICE
    if [ -z "$FW_CHOICE" ]; then
        case "$EXISTING_MODE" in
            ufw) FW_CHOICE=1 ;;
            iptables) FW_CHOICE=2 ;;
        esac
    fi
else
    read -r -p "Выберите файрвол [1–2]: " FW_CHOICE
fi

case $FW_CHOICE in
    1) MODE="ufw" ;;
    2) MODE="iptables" ;;
    *) echo "Неверный выбор. Выход."; exit 1 ;;
esac

validate_config || exit 1
if [ "$SOURCE_MODE" = xray ] && { [ ! -f "$LOG_FILE" ] || [ ! -r "$LOG_FILE" ]; }; then
    if [ ! -f "$CONF" ] && [ ! -f "$S" ]; then
        printf '[ERROR] Журнал Xray отсутствует или недоступен: %s. Включите access.log или выберите conntrack.\n' "$LOG_FILE" >&2
        exit 1
    fi
    printf '[WARN] Журнал Xray отсутствует или недоступен: %s. До его появления новые IP из Xray не поступают.\n' "$LOG_FILE" >&2
fi
[ -n "$IPAPI_KEY" ] || echo "[!] Бесплатный ip-api использует HTTP; ответы могут быть подменены. Для коммерческого использования необходим Pro."

# ------------------------------------------------------------
# Установка пакетов
# ------------------------------------------------------------
# При работающем NAT переключение на UFW затрагивает его способ сохранения.
# Не меняем конфигурацию шлюза автоматически: предложим режим iptables.
if [ "$MODE" = ufw ]; then
    for nat_cmd in iptables-save ip6tables-save; do
        command -v "$nat_cmd" >/dev/null || continue
        nat_rules=$("$nat_cmd" -t nat 2>/dev/null) || { echo "[ERROR] Не удалось проверить NAT ($nat_cmd)" >&2; exit 1; }
        if grep -Eq -- '-j (SNAT|DNAT|MASQUERADE|NETMAP|REDIRECT)' <<< "$nat_rules"; then
            echo "[ERROR] Обнаружен NAT: используйте iptables, UFW автоматически не переключаю." >&2; exit 1
        fi
    done
fi
# Не переключаем активный файрвол автоматически: это отдельная операция.
if [ "$MODE" = ufw ] && systemctl is-enabled --quiet netfilter-persistent 2>/dev/null; then
    echo "[ERROR] netfilter-persistent включён. Сначала согласуйте миграцию файрвола; пакет автоматически не удаляется." >&2; exit 1
fi
if [ "$MODE" = iptables ] && command -v ufw >/dev/null && ufw status | grep -q '^Status: active'; then
    echo "[ERROR] Активен UFW. Для безопасного перехода согласуйте миграцию файрвола отдельно." >&2; exit 1
fi
# Снимок до установки пакетов и любых изменений. Резервные копии сохраняются.
install -d -m 700 "$CONF_DIR" "$STATE_DIR" "$CONF_DIR/backup" || exit 1
BACKUP_DIR=$(mktemp -d "$CONF_DIR/backup/$(date +%Y%m%d-%H%M%S).XXXXXXXX") || exit 1
MANIFEST="$BACKUP_DIR/manifest"
: > "$MANIFEST"
backup_file() {
    local f=$1 dest="$BACKUP_DIR/$(echo "$1" | tr '/' '_')"
    [ ! -L "$f" ] || { echo "Символическая ссылка: $f" >&2; return 1; }
    if [ -e "$f" ]; then
        [ -f "$f" ] && [ "$(stat -c %h "$f")" = 1 ] || return 1
        cp -a -- "$f" "$dest" || return 1
        printf '1\t%s\t%s\n' "$f" "$dest" >> "$MANIFEST"
    else
        printf '0\t%s\t%s\n' "$f" "$dest" >> "$MANIFEST"
    fi
}
for f in "$S" "$CONF" "$WHITELIST_TARGET" "$OLD_REASSESSED" /usr/local/etc/nlb_whitelist.local.txt \
    /etc/ufw/user.rules /etc/ufw/user6.rules /etc/ufw/before.rules /etc/ufw/before6.rules \
    /etc/iptables/rules.v4 /etc/iptables/rules.v6 /etc/logrotate.d/nlb \
    /etc/systemd/system/nlb-ipset.service /etc/systemd/system/nlb-update.service; do
    backup_file "$f" || exit 1
done
# Сохраняем файлы состояния, включая позицию журнала и квоты.
cp -a "$STATE_DIR" "$BACKUP_DIR/state" || exit 1
if ! command -v crontab >/dev/null; then
    : > "$BACKUP_DIR/crontab"
elif crontab -l > "$BACKUP_DIR/crontab" 2> "$WORK_DIR/cron.err"; then
    touch "$BACKUP_DIR/cron.present"
elif ! grep -qi 'no crontab' "$WORK_DIR/cron.err"; then
    cat "$WORK_DIR/cron.err" >&2; exit 1
fi
for fam in 4 6; do
    cmd=iptables-save; [ "$fam" = 4 ] || cmd=ip6tables-save
    if command -v "$cmd" >/dev/null; then "$cmd" > "$BACKUP_DIR/iptables-save.v$fam" || exit 1; fi
done
for unit in nlb-ipset nlb-update ufw netfilter-persistent; do
    systemctl is-enabled "$unit" > "$BACKUP_DIR/$unit.enabled" 2>/dev/null || :
done
# Снимок только собственных наборов, не чужих ipset.
if command -v ipset >/dev/null; then
    ipset list -n > "$WORK_DIR/sets" || exit 1
    date +%s > "$BACKUP_DIR/sets.time"
    for name in nlb_ban_v4 nlb_ban_v6 nlb_ok_v4 nlb_ok_v6 nlb_wl_v4 nlb_wl_v6 nlb_seen_v4 nlb_seen_v6; do
        if grep -qx "$name" "$WORK_DIR/sets"; then ipset save "$name" > "$BACKUP_DIR/$name.set" || exit 1; fi
    done
fi
rollback_install() {
    local rc=$1 f present dest fam cmd unit status set elapsed bad=0
    trap - EXIT INT TERM
    if [ "$rc" -ne 0 ]; then
        echo "[!] Установка прервана, восстанавливаю прежние конфиги: $BACKUP_DIR" >&2
        while IFS=$'\t' read -r present f dest; do
            if [ "$present" = 1 ]; then
                mkdir -p "$(dirname "$f")" && atomic_write "$dest" "$f" "$(stat -c %a "$dest")" || bad=1
            else rm -f -- "$f" || bad=1; fi
        done < "$MANIFEST"
        # Квоты не откатываем: уже выполненные внешние запросы нельзя отменить.
        for f in "$STATE_DIR"/* "$BACKUP_DIR/state"/*; do
            [ -e "$f" ] || continue
            set=${f##*/}; [ "$set" = api-limits.state ] && continue
            if [ -f "$BACKUP_DIR/state/$set" ]; then atomic_write "$BACKUP_DIR/state/$set" "$STATE_DIR/$set" 600 || bad=1
            elif [[ $f == "$STATE_DIR/"* ]]; then rm -f -- "$f" || bad=1; fi
        done
        if [ -f "$BACKUP_DIR/cron.present" ]; then crontab "$BACKUP_DIR/crontab" || bad=1; else crontab -r 2>/dev/null || :; fi
        if command -v ipset >/dev/null; then
            elapsed=0
            [ ! -f "$BACKUP_DIR/sets.time" ] || elapsed=$(( $(date +%s) - $(cat "$BACKUP_DIR/sets.time") ))
            ((elapsed<0)) && elapsed=0
            for set in nlb_ban_v4 nlb_ban_v6 nlb_ok_v4 nlb_ok_v6 nlb_wl_v4 nlb_wl_v6 nlb_seen_v4 nlb_seen_v6; do
                [ -f "$BACKUP_DIR/$set.set" ] || continue
                if ipset list -t "$set" >/dev/null 2>&1; then ipset flush "$set" || bad=1; fi
                awk -v age="$elapsed" '$1=="add" {for(i=1;i<NF;i++) if($i=="timeout" && $(i+1)>0) {if($(i+1)<=age) next; $(i+1)-=age}} {print}' "$BACKUP_DIR/$set.set" | ipset restore -exist || bad=1
            done
        fi
        # Полный снимок нужен для восстановления после неудачного reload UFW.
        for fam in 4 6; do
            cmd=iptables-restore; [ "$fam" = 4 ] || cmd=ip6tables-restore
            [ ! -f "$BACKUP_DIR/iptables-save.v$fam" ] || "$cmd" -w 10 < "$BACKUP_DIR/iptables-save.v$fam" || bad=1
        done
        if command -v ipset >/dev/null; then
            for set in nlb_ban_v4 nlb_ban_v6 nlb_ok_v4 nlb_ok_v6 nlb_wl_v4 nlb_wl_v6 nlb_seen_v4 nlb_seen_v6; do
                [ ! -f "$BACKUP_DIR/$set.set" ] || continue
                if ipset list -t "$set" >/dev/null 2>&1; then ipset destroy "$set" || bad=1; fi
            done
        fi
        systemctl daemon-reload || bad=1
        for unit in nlb-ipset nlb-update ufw netfilter-persistent; do
            status=$(cat "$BACKUP_DIR/$unit.enabled")
            case "$status" in enabled) systemctl enable "$unit" >/dev/null 2>&1 || bad=1 ;; disabled|not-found|'') systemctl disable "$unit" >/dev/null 2>&1 || : ;; esac
        done
        [ "$bad" = 0 ] || echo "[ERROR] Откат неполный, проверьте снимок $BACKUP_DIR" >&2
    fi
    rm -rf -- "$WORK_DIR"
    exit "$rc"
}
trap 'rollback_install $?' EXIT
printf '[*] Резервные копии: %s\n' "$BACKUP_DIR"

export DEBIAN_FRONTEND=noninteractive
if [ "$MODE" = "ufw" ]; then
    if ! command -v ufw >/dev/null; then
        run_with_progress 'Обновление индексов APT' apt-get update -qq && run_with_progress 'Установка UFW' apt-get install -y -qq ufw || exit 1
    fi
    if ! grep -qiE '^[[:space:]]*IPV6=yes[[:space:]]*$' /etc/default/ufw; then
        echo "[ERROR] UFW IPv6 отключён: для двухстековой интеграции включите IPV6=yes после проверки правил доступа." >&2; exit 1
    fi
    if ! ufw status | grep -q '^Status: active'; then
        echo "[ERROR] UFW не активен. Настройте доступ SSH и включите UFW вручную." >&2; exit 1
    fi
else
    mkdir -p /etc/iptables || exit 1
    echo "iptables-persistent iptables-persistent/autosave_v4 boolean false" | debconf-set-selections || exit 1
    echo "iptables-persistent iptables-persistent/autosave_v6 boolean false" | debconf-set-selections || exit 1
    run_with_progress 'Обновление индексов APT' apt-get update -qq && run_with_progress 'Установка iptables' apt-get install -y -qq iptables iptables-persistent || exit 1
fi
newcron=0
command -v crontab >/dev/null || newcron=1
run_with_progress 'Обновление индексов APT' apt-get update -qq && run_with_progress 'Установка зависимостей' apt-get install -y -qq ipset curl jq logrotate python3 cron || exit 1
for cmd in ipset jq curl python3 crontab iptables ip6tables; do command -v "$cmd" >/dev/null || exit 1; done
if [ "$newcron" = 1 ]; then
    run_with_progress 'Запуск cron' systemctl enable --now cron.service || exit 1
fi

if [ "$SOURCE_MODE" = "conntrack" ]; then
    echo -e "${B_CYAN}[INFO]${NC} Установка conntrack и iproute2..."
    run_with_progress 'Установка conntrack' apt-get install -y conntrack iproute2 -qq || exit 1
    if ! command -v conntrack >/dev/null || ! command -v ip >/dev/null; then
        echo -e "${B_RED}[ERROR]${NC} Не удалось установить conntrack или iproute2."
        exit 1
    fi
fi

# ------------------------------------------------------------
# Конфиг с секретами: права 600, значения записываются через printf %q
# ------------------------------------------------------------
{
    echo "# Конфигурация NLB. Файл содержит ключи, права 600."
    echo "# BAN_TTL: срок бана, секунды. OK_TTL: срок кэша мобильных адресов."
    echo "# ERR_TTL: срок кэша при недоступности сервисов."
    printf 'MODE=%q\n' "$MODE"
    printf 'SOURCE_MODE=%q\n' "$SOURCE_MODE"
    printf 'API_KEY=%q\n' "$API_KEY"
    printf 'IPAPI_KEY=%q\n' "$IPAPI_KEY"
    printf 'PROXY=%q\n' "$PROXY"
    printf 'BAN_TTL=%q\n' "$BAN_TTL"
    printf 'OK_TTL=%q\n' "$OK_TTL"
    printf 'ERR_TTL=%q\n' "$ERR_TTL"
    printf 'PROXYCHECK_DAILY_LIMIT=%q\n' "$PROXYCHECK_DAILY_LIMIT"
    printf 'IPAPI_MIN_INTERVAL=%q\n' "$IPAPI_MIN_INTERVAL"
    printf 'MAX_PENDING=%q\n' "$MAX_PENDING"
    printf 'WL_INTERVAL=%q\n' "$WL_INTERVAL"
    printf 'CONNTRACK_INTERVAL=%q\n' "$CONNTRACK_INTERVAL"
    printf 'LOG_FILE=%q\n' "$LOG_FILE"
} > "$WORK_DIR/config" || exit 1
atomic_write "$WORK_DIR/config" "$CONF" 600 || exit 1

# После возвращения с conntrack на Xray начинаем с актуального хвоста лога,
# а не с позиции, сохранённой перед прежним переключением.
if [ "$EXISTING_SOURCE_MODE" = "conntrack" ] && [ "$SOURCE_MODE" = "xray" ]; then
    rm -f "$STATE_DIR/log.state"
fi

# --- Ротация логов: храним только последние 7 дней, чтобы не раздувать диск ---
cat << 'LOGROTATE_EOF' > "$WORK_DIR/logrotate"
/var/log/nlb_update.log /var/log/nlb_decisions.log {
    daily
    rotate 7
    missingok
    notifempty
    compress
    delaycompress
}

LOGROTATE_EOF
atomic_write "$WORK_DIR/logrotate" /etc/logrotate.d/nlb 644 || exit 1

# ------------------------------------------------------------------
# Обновлятор. Секретов внутри нет: всё читается из /etc/nlb/nlb.conf
# Подкоманды: update (по умолчанию) | restore | whitelist | ensure-rules | remove-filter-rules | ensure-source-rules | reset-source-rules | import-bans
# ------------------------------------------------------------------
cat << 'UPDATER_EOF' > "$WORK_DIR/updater"
#!/bin/bash
export LC_ALL=C
umask 077
set -o pipefail
validate_config() {
    local k v min max
    for k in BAN_TTL OK_TTL ERR_TTL PROXYCHECK_DAILY_LIMIT IPAPI_MIN_INTERVAL MAX_PENDING WL_INTERVAL CONNTRACK_INTERVAL; do
        v=${!k}
        case "$k" in
            BAN_TTL|OK_TTL|ERR_TTL) min=1; max=2147483 ;;
            PROXYCHECK_DAILY_LIMIT) min=1; max=1000000 ;;
            IPAPI_MIN_INTERVAL) min=2; max=3600 ;;
            MAX_PENDING) min=1; max=1000000 ;;
            *) min=60; max=31536000 ;;
        esac
        [[ $v =~ ^[1-9][0-9]{0,8}$ ]] && ((v>=min && v<=max)) || { printf 'Некорректный параметр %s\n' "$k" >&2; return 1; }
    done
    [[ $MODE == iptables || $MODE == ufw ]] && [[ $SOURCE_MODE == xray || $SOURCE_MODE == conntrack ]] || return 1
    [[ $LOG_FILE == /* && $LOG_FILE != *$'\n'* ]] || return 1
    for v in "$API_KEY" "$IPAPI_KEY" "$PROXY"; do
        [[ $v != *[[:cntrl:]]* ]] || return 1
    done
}
atomic_write() { # src dest mode
    local src=$1 dest=$2 mode=$3 tmp
    [ ! -L "$dest" ] && { [ ! -e "$dest" ] || { [ -f "$dest" ] && [ "$(stat -c %h -- "$dest")" = 1 ]; }; } || return 1
    tmp=$(mktemp "${dest}.tmp.XXXXXXXX") || return 1
    if ! install -m "$mode" -- "$src" "$tmp" || ! mv -fT -- "$tmp" "$dest"; then rm -f -- "$tmp"; return 1; fi
}
iptables() { command iptables -w 10 "$@"; }
ip6tables() { command ip6tables -w 10 "$@"; }


CONF="/etc/nlb/nlb.conf"
if [ -r "$CONF" ]; then
    # shellcheck source=/dev/null
    [ ! -L "$CONF" ] && [ "$(stat -c %u "$CONF")" = 0 ] && [[ $(stat -c %a "$CONF") =~ ^[0-7]00$ ]] || exit 1
    . "$CONF" || exit 1
fi
MODE="${MODE:-iptables}"
SOURCE_MODE="${SOURCE_MODE:-xray}"

API_KEY="${API_KEY:-}"
IPAPI_KEY="${IPAPI_KEY:-}"
PROXY="${PROXY:-}"
BAN_TTL="${BAN_TTL:-604800}"
OK_TTL="${OK_TTL:-43200}"
ERR_TTL="${ERR_TTL:-600}"
PROXYCHECK_DAILY_LIMIT="${PROXYCHECK_DAILY_LIMIT:-1000}"
IPAPI_MIN_INTERVAL="${IPAPI_MIN_INTERVAL:-2}"
MAX_PENDING="${MAX_PENDING:-10000}"
WL_INTERVAL="${WL_INTERVAL:-3600}"
CONNTRACK_INTERVAL="${CONNTRACK_INTERVAL:-900}"
validate_config || exit 1
LOG_FILE="${LOG_FILE:-/usr/local/x-ui/access.log}"
WHITELIST_FILE="/usr/local/etc/nlb_whitelist.txt"
WHITELIST_URL="https://raw.githubusercontent.com/sngvy/NLBInstaller/main/nlb_whitelist.txt"
STATE_DIR="/var/lib/nlb"
SAVE_FILE="$STATE_DIR/ipsets.save"
SAVE_DIRTY="$STATE_DIR/ipsets.dirty"
RESTORE_PENDING="$STATE_DIR/ipsets.restore.pending"
LOG_STATE="$STATE_DIR/log.state"
PENDING="$STATE_DIR/pending.list"
API_LIMIT_STATE="$STATE_DIR/api-limits.state"
WL_STAMP="$STATE_DIR/wl.checked"
WL_APPLIED="$STATE_DIR/wl.applied.sha256"
WL_REMOTE="$STATE_DIR/wl.remote"
WL_LOCAL="/usr/local/etc/nlb_whitelist.local.txt"
WL_LOCAL_PREV="$STATE_DIR/wl.local.applied"
CT_STAMP="$STATE_DIR/conntrack.checked"
DECISIONS_LOG="/var/log/nlb_decisions.log"
MAX_LOG_BYTES=20971520
FIRST_RUN_BYTES=131072
BAN4="nlb_ban_v4"; BAN6="nlb_ban_v6"
OK4="nlb_ok_v4";   OK6="nlb_ok_v6"
WL4="nlb_wl_v4";   WL6="nlb_wl_v6"
ALL_SETS="$BAN4 $BAN6 $OK4 $OK6 $WL4 $WL6"
SEEN4="nlb_seen_v4"; SEEN6="nlb_seen_v6"

log()  { echo "$(date '+%Y-%m-%d %H:%M:%S') $*"; }
dlog() { echo "$(date '+%Y-%m-%d %H:%M:%S') $*" >> "$DECISIONS_LOG"; }

CMD="${1:-update}"
DIRTY=0

mkdir -p "$STATE_DIR" || exit 1
if ! command -v ipset >/dev/null; then
    log "[ERROR] ipset не найден"
    exit 1
fi

# Не даём запускаться параллельно с предыдущей ещё не завершившейся копией
if [ "${NLB_INSTALL_LOCK:-}" = 1 ] && [ -e /proc/$$/fd/200 ]; then
    flock -n 200 || exit 1
else
    exec 200>/var/lock/update-nlb.lock || exit 1
    if [ "$CMD" = "update" ]; then flock -n 200 || exit 0
    else flock -w 120 200 || { log "[ERROR] Не удалось получить блокировку"; exit 1; }; fi
fi

TMP_DIR=$(mktemp -d) || exit 1
trap 'rm -rf "$TMP_DIR"' EXIT

# ------------------------------------------------------------------
# Наборы ipset. Таймаут задаётся для каждой записи при добавлении,
# поэтому параметры наборов не зависят от значений в конфиге.
# ------------------------------------------------------------------
create_sets() {
    ipset create -exist "$BAN4" hash:ip family inet  timeout 0 maxelem 262144 || return 1
    ipset create -exist "$BAN6" hash:ip family inet6 timeout 0 maxelem 262144 || return 1
    ipset create -exist "$OK4"  hash:ip family inet  timeout 0 maxelem 262144 || return 1
    ipset create -exist "$OK6"  hash:ip family inet6 timeout 0 maxelem 262144 || return 1
    ipset create -exist "$WL4"  hash:net family inet  maxelem 65536 || return 1
    ipset create -exist "$WL6"  hash:net family inet6 maxelem 65536 || return 1
    # Эти наборы пополняются прямо в mangle/PREROUTING, после conntrack, но до фильтра INPUT.
    # Записи живут 15 минут; необработанные IP дополнительно хранятся в pending.list.
    if [ "$SOURCE_MODE" = "conntrack" ]; then
        ipset create -exist "$SEEN4" hash:ip family inet  timeout 900 maxelem 524288 || return 1
        ipset create -exist "$SEEN6" hash:ip family inet6 timeout 900 maxelem 524288 || return 1
    fi
}

restore_sets() {
    local age stamp set wanted="$ALL_SETS" missing=0
    # В работающие наборы снимок не накладываем: это обновляет относительные TTL.
    ipset list -n > "$TMP_DIR/existing-sets" || return 1
    : > "$TMP_DIR/missing-sets" || return 1
    for set in $wanted; do
        if ! grep -Fxq "$set" "$TMP_DIR/existing-sets"; then
            printf '%s\n' "$set" >> "$TMP_DIR/missing-sets" || return 1
        fi
    done
    if [ -f "$RESTORE_PENDING" ]; then cat "$RESTORE_PENDING" >> "$TMP_DIR/missing-sets" || return 1; fi
    if [ -s "$TMP_DIR/missing-sets" ]; then
        missing=1
        sort -u "$TMP_DIR/missing-sets" > "$TMP_DIR/restore.pending" || return 1
        atomic_write "$TMP_DIR/restore.pending" "$RESTORE_PENDING" 600 || return 1
    fi
    create_sets || return 1
    [ "$missing" = 1 ] || return 0
    if [ -s "$SAVE_FILE" ]; then
        stamp=$(awk 'NR==1 && $1=="#" && $2=="NLB-SAVED-AT" {print $3}' "$SAVE_FILE") || return 1
        [[ $stamp =~ ^[0-9]{1,12}$ ]] || stamp=$(stat -c %Y "$SAVE_FILE") || return 1
        age=$(( $(date +%s) - stamp )); ((age<0)) && age=0
        awk -v age="$age" '
            FILENAME==ARGV[1] {missing[$1]=1; next}
            $1=="add" && $2 ~ /^nlb_(ban|ok|wl)_v[46]$/ && ($2 in missing) {
                for(i=1;i<NF;i++) if($i=="timeout" && $(i+1)>0) {if($(i+1)<=age) next; $(i+1)-=age}
                print
            }' "$RESTORE_PENDING" "$SAVE_FILE" > "$TMP_DIR/restore" || return 1
        if [ -s "$TMP_DIR/restore" ]; then ipset restore -exist < "$TMP_DIR/restore" || return 1; fi
    fi
    # Повторно загружаем whitelist после исчезновения любого набора.
    rm -f -- "$WL_APPLIED" || return 1
    touch "$SAVE_DIRTY" || return 1
    rm -f -- "$RESTORE_PENDING"
}
save_sets() {
    local s
    printf '# NLB-SAVED-AT %s\n' "$(date +%s)" > "$TMP_DIR/save" || return 1
    for s in $ALL_SETS; do ipset save "$s" >> "$TMP_DIR/save" || return 1; done
    atomic_write "$TMP_DIR/save" "$SAVE_FILE" 600 || return 1
    rm -f -- "$SAVE_DIRTY"
}

# sets_for <ip>: выбирает наборы по семейству адреса
sets_for() {
    if [[ "$1" == *:* ]]; then
        S_BAN="$BAN6"; S_OK="$OK6"; S_WL="$WL6"
    else
        S_BAN="$BAN4"; S_OK="$OK4"; S_WL="$WL4"
    fi
}

# Код 1 — адрес отсутствует, код 2 — проверка не удалась.
set_contains() {
    local result
    if result=$(ipset test "$1" "$2" 2>&1); then return 0; fi
    if [[ $result == *'is NOT in set'* ]]; then return 1; fi
    log "[ERROR] ipset test $1: $result" >&2
    return 2
}

# Атомарная замена содержимого набора hash:net: наполняем временный и меняем местами
prepare_set() {
    local set=$1 fam=$2 file=$3 tmp="${1}_tmp"
    ipset destroy "$tmp" 2>/dev/null || :
    ipset create "$tmp" hash:net family "$fam" maxelem 65536 || return 1
    if ! sed "s/^/add $tmp /" "$file" | ipset restore -exist; then
        ipset destroy "$tmp" 2>/dev/null || :; return 1
    fi
}

# ------------------------------------------------------------------
# curl: адрес и прокси передаются через stdin (-K -), чтобы ключи
# и пароль прокси не были видны в списке процессов
# ------------------------------------------------------------------
cfg_esc() {
    local s="${1//\\/\\\\}"
    printf '%s' "${s//\"/\\\"}"
}

curl_get() {
    local -a opts=()
    [ -z "${3:-}" ] || opts=(-D "$3")
    {
        printf 'url = "%s"\n' "$(cfg_esc "$1")"
        [ -n "$PROXY" ] && printf 'proxy = "%s"\n' "$(cfg_esc "$PROXY")"
        true
    } | curl -q -fs --max-time "$2" "${opts[@]}" -K -
}

# ------------------------------------------------------------------
# Whitelist: скачиваем не чаще WL_INTERVAL, пересобираем файл как раньше
# (версия из репозитория + локальные подсети, которых там нет),
# при изменениях загружаем в ipset и снимаем баны с попавших в whitelist.
# ------------------------------------------------------------------
split_cidrs() {
    python3 - "$@" <<'PY_CIDR'
import ipaddress,sys
src,v4,v6,m4,m6=sys.argv[1:]
seen=set()
with open(src) as f, open(v4,'w') as a, open(v6,'w') as b:
    for line in f:
        line=line.split('#',1)[0].strip()
        if not line: continue
        try:
            net=ipaddress.ip_network(line,strict=False)
            if net.prefixlen < int(m4 if net.version==4 else m6): raise ValueError('too broad')
        except ValueError:
            print('Invalid whitelist entry: '+line,file=sys.stderr); sys.exit(1)
        if net not in seen:
            seen.add(net); print(net,file=a if net.version==4 else b)
PY_CIDR
}
load_whitelist_sets() {
    local v4="$TMP_DIR/wl4" v6="$TMP_DIR/wl6"
    [ -f "$WHITELIST_FILE" ] || return 1
    split_cidrs "$WHITELIST_FILE" "$v4" "$v6" 8 16 || return 1
    prepare_set "$WL4" inet "$v4" || return 1
    if ! prepare_set "$WL6" inet6 "$v6"; then ipset destroy "${WL4}_tmp" || :; return 1; fi
    if ! ipset swap "${WL4}_tmp" "$WL4"; then
        ipset destroy "${WL4}_tmp"; ipset destroy "${WL6}_tmp"; return 1
    fi
    if ! ipset swap "${WL6}_tmp" "$WL6"; then
        ipset swap "${WL4}_tmp" "$WL4" || log '[ERROR] Не удалось откатить IPv4 whitelist'
        ipset destroy "${WL4}_tmp"; ipset destroy "${WL6}_tmp"; return 1
    fi
    ipset destroy "${WL4}_tmp" && ipset destroy "${WL6}_tmp"
}

prune_whitelisted_bans() {
    local pair ban wl ip dump rc
    for pair in "$BAN4:$WL4" "$BAN6:$WL6"; do
        ban="${pair%%:*}"; wl="${pair##*:}"
        dump="$TMP_DIR/$ban.dump"
        ipset save "$ban" > "$dump" || return 1
        while read -r ip; do
            set_contains "$wl" "$ip"; rc=$?
            case "$rc" in
                0) ipset del -exist "$ban" "$ip" || return 1; dlog "$ip в whitelist, бан снят" ;;
                1) ;;
                *) return 1 ;;
            esac
        done < <(awk '$1 == "add" {print $3}' "$dump")
    done
    return 0
}

apply_whitelist() {
    local current_sha
    [ -f "$WHITELIST_FILE" ] || { log "[ERROR] Локальный whitelist отсутствует"; return 1; }
    current_sha=$(sha256sum "$WHITELIST_FILE" | awk '{print $1}') || return 1
    touch "$SAVE_DIRTY" || return 1
    if ! load_whitelist_sets || ! prune_whitelisted_bans; then
        log "[ERROR] Не удалось применить whitelist к ipset"
        return 1
    fi
    touch "$SAVE_DIRTY" || return 1
    printf '%s\n' "$current_sha" > "$TMP_DIR/wl.sha" && atomic_write "$TMP_DIR/wl.sha" "$WL_APPLIED" 600 || return 1
    DIRTY=1
}

build_whitelist() {
    local remote=$1 newf="$TMP_DIR/wl.new" local_new="$TMP_DIR/wl.local"
    # При первой миграции всё, что отсутствует в текущем upstream, сохраняем
    # как пользовательское: достоверно определить происхождение невозможно.
    python3 - "$remote" "$WL_REMOTE" "$WL_LOCAL" "$WHITELIST_FILE" "$newf" "$local_new" "$WL_LOCAL_PREV" <<'PY_WL'
import sys, pathlib, ipaddress
remote,prev,local,combined,out,localout,localprev=map(pathlib.Path,sys.argv[1:])
def read(p):
    if not p.exists(): return set()
    r=set()
    for l in p.read_text().splitlines():
        l=l.split('#',1)[0].strip()
        if l: r.add(ipaddress.ip_network(l,strict=False))
    return r
r=read(remote)
if not r: raise SystemExit('Empty upstream whitelist')
old=read(prev) if prev.exists() else r
loc=read(local)
# Поддерживаем ручное добавление в старый общий файл, но не превращаем
# удалённые upstream сети в локальные дополнения при последующих обновлениях.
loc |= read(combined)-old-r-read(localprev)
for p,nets in ((out,r|loc),(localout,loc)):
    p.write_text(''.join(f'{n}\n' for n in sorted(nets,key=lambda n:(n.version,int(n.network_address),n.prefixlen))))
PY_WL
    [ $? = 0 ] || return 1
    split_cidrs "$newf" "$TMP_DIR/check4" "$TMP_DIR/check6" 8 16 || return 1
    mkdir -p "$(dirname "$WHITELIST_FILE")" || return 1
    atomic_write "$local_new" "$WL_LOCAL" 600 && atomic_write "$newf" "$WHITELIST_FILE" 644 && atomic_write "$remote" "$WL_REMOTE" 600 && atomic_write "$local_new" "$WL_LOCAL_PREV" 600
}

refresh_whitelist() {  # аргумент force — игнорировать интервал
    local now remote current_sha applied_sha
    now=$(date +%s)
    if [ "$1" = "force" ] || [ ! -f "$WHITELIST_FILE" ] || [ ! -f "$WL_STAMP" ] \
       || [ $((now - $(stat -c %Y "$WL_STAMP"))) -ge "$WL_INTERVAL" ]; then
        remote="$TMP_DIR/wl.remote"
        if curl_get "$WHITELIST_URL" 20 > "$remote" 2>/dev/null && [ -s "$remote" ]; then
            if build_whitelist "$remote"; then
                touch "$WL_STAMP" || return 1
                log "[SUCCESS] Whitelist обновлён; локальные сети сохранены"
            else
                log "[WARN] Upstream whitelist не прошёл проверку, сохранён предыдущий"
            fi
        else
            log "[WARN] Не удалось скачать whitelist из репозитория, работаю с текущим локальным файлом"
            # повторная попытка через 10 минут
            touch -d "@$((now - WL_INTERVAL + 600))" "$WL_STAMP"
        fi
    fi
    [ -f "$WHITELIST_FILE" ] || { log "[ERROR] Локальный whitelist отсутствует"; return 1; }
    current_sha=$(sha256sum "$WHITELIST_FILE" | awk '{print $1}') || return 1
    applied_sha=$(cat "$WL_APPLIED" 2>/dev/null)
    if [ -s "$WL_REMOTE" ] && { ! cmp -s "$WL_LOCAL" "$WL_LOCAL_PREV" || [ "$current_sha" != "$applied_sha" ]; }; then
        build_whitelist "$WL_REMOTE" || return 1
        current_sha=$(sha256sum "$WHITELIST_FILE" | awk '{print $1}') || return 1
    fi
    if [ "$1" = "force" ] || [ "$current_sha" != "$applied_sha" ]; then
        apply_whitelist || return 1
    fi
}

# ------------------------------------------------------------------
# classify_ip <ip>
# Запрашивает proxycheck.io и ip-api.com одновременно.
# Логика прежняя: если хотя бы один сервис считает адрес мобильным
# (proxycheck: Wireless, либо ip-api: mobile=true) — не блокируем.
# Блокируем, только если ни один не подтвердил мобильность и хотя бы
# один явно подтвердил, что адрес не мобильный. Приоритета сервисов нет.
# Результат в переменной VERDICT: block | mobile | unknown
# ------------------------------------------------------------------
if [ -n "$API_KEY" ]; then
    PC_URL_TPL="https://proxycheck.io/v2/@IP@?key=$API_KEY&vpn=1&asn=1"
else
    PC_URL_TPL="https://proxycheck.io/v2/@IP@?vpn=1&asn=1"
fi

# Pro-тариф (ключ задан) работает по HTTPS, бесплатный — только HTTP.
if [ -n "$IPAPI_KEY" ]; then
    IPAPI_URL_TPL="https://pro.ip-api.com/json/@IP@?key=$IPAPI_KEY&fields=status,message,mobile,proxy,hosting,query"
else
    IPAPI_URL_TPL="http://ip-api.com/json/@IP@?fields=status,message,mobile,proxy,hosting,query"
fi

classify_ip() {
    local ip="$1" safe_ip="${1//:/%3A}" d pc_json ipapi_json pc_type ipapi_status ipapi_mobile
    local pc_says_mobile="false" pc_says_not_mobile="false"
    local ipapi_says_mobile="false" ipapi_says_not_mobile="false" decision_ru
    local pc_pid ia_pid=''
    d=$(mktemp -d "$TMP_DIR/c.XXXXXX") || return 1
    curl_get "${PC_URL_TPL//@IP@/$safe_ip}" 5 > "$d/pc" 2>/dev/null & pc_pid=$!
    if (( $(date +%s) >= ${API_IPAPI_BLOCK_UNTIL:-0} )); then
        curl_get "${IPAPI_URL_TPL//@IP@/$safe_ip}" 5 "$d/headers" > "$d/ia" 2>/dev/null & ia_pid=$!
    else : > "$d/ia"; fi
    wait "$pc_pid" || : > "$d/pc"
    if [ -n "$ia_pid" ]; then wait "$ia_pid" || : > "$d/ia"; fi
    if [ -s "$d/headers" ]; then
        local rl ttl status
        rl=$(awk 'tolower($1)=="x-rl:" {gsub(/\r/,"",$2); v=$2} END{print v}' "$d/headers")
        ttl=$(awk 'tolower($1)=="x-ttl:" {gsub(/\r/,"",$2); v=$2} END{print v}' "$d/headers")
        status=$(awk '/^HTTP\// {v=$2} END{print v}' "$d/headers")
        if [[ $rl == 0 || $status == 429 ]]; then
            [[ $ttl =~ ^[0-9]{1,5}$ ]] || ttl=60
            ((10#$ttl>0)) || ttl=60
            API_IPAPI_BLOCK_UNTIL=$(( $(date +%s) + 10#$ttl ))
            save_api_limits || { rm -rf "$d"; return 1; }
        fi
    fi
    pc_json=$(cat "$d/pc"); ipapi_json=$(cat "$d/ia")
    rm -rf "$d"

    pc_type=$(echo "$pc_json" | jq -r --arg ip "$ip"  'if .status=="ok" or .status=="warning" then (.[$ip].type // "Unknown") else "Unknown" end' 2>/dev/null)
    pc_type="${pc_type:-Unknown}"
    [ "$pc_type" = "Wireless" ] && pc_says_mobile="true"
    { [ "$pc_type" = "Business" ] || [ "$pc_type" = "Residential" ]; } && pc_says_not_mobile="true"
    ipapi_status=$(echo "$ipapi_json" | jq -r '.status // "fail"' 2>/dev/null)
    ipapi_status="${ipapi_status:-fail}"
    ipapi_mobile=$(echo "$ipapi_json" | jq -r 'if (.mobile|type)=="boolean" then (.mobile|tostring) else "unknown" end' 2>/dev/null)
    ipapi_mobile="${ipapi_mobile:-unknown}"
    if [ "$ipapi_status" = "success" ]; then
        [ "$ipapi_mobile" = "true" ] && ipapi_says_mobile="true"
        [ "$ipapi_mobile" = "false" ] && ipapi_says_not_mobile="true"
    fi
    # Свод решений: OR по "мобильный", без приоритета сервисов
    if [ "$pc_says_mobile" = "true" ] || [ "$ipapi_says_mobile" = "true" ]; then
        VERDICT="mobile"; decision_ru="не блокировать"
    elif [ "$pc_says_not_mobile" = "true" ] || [ "$ipapi_says_not_mobile" = "true" ]; then
        VERDICT="block"; decision_ru="блокировать"
    else
        VERDICT="unknown"; decision_ru="не блокировать"
    fi
    if [ -z "$pc_json" ] && [ "$ipapi_status" = "fail" ]; then
        dlog "[ERROR] $ip proxycheck и ip-api недоступны, решение по умолчанию: $decision_ru"
    else
        dlog "$ip proxycheck=$pc_type ip-api=$ipapi_mobile → $decision_ru"
    fi
}

# ------------------------------------------------------------------
# Чтение только новых строк лога: запоминаем inode и позицию.
# Ротация или усечение файла — читаем с начала. Неполная последняя
# строка остаётся до следующего запуска.
# ------------------------------------------------------------------
read_new_log() {
    local out=$1
    NEW_STATE=""
    : > "$out" || return 1
    [ -r "$LOG_FILE" ] || return 0
    NEW_STATE=$(python3 - "$LOG_FILE" "$LOG_STATE" "$out" "$FIRST_RUN_BYTES" "$MAX_LOG_BYTES" <<'PY_LOG'
import os,sys,pathlib
log,state,out,first,cap=sys.argv[1:]; first=int(first); cap=int(cap)
old=None; off=0
try:
    ino,off=pathlib.Path(state).read_text().split(); old=int(ino); off=int(off)
    if off<0: raise ValueError()
except (OSError,ValueError): old=None; off=0
with open(log,'rb') as current,open(out,'wb') as dst:
    st=os.fstat(current.fileno()); size=st.st_size; inode=st.st_ino
    def take(f,start,end):
        # Отбрасываем только первую неполную строку при чтении произвольного хвоста.
        start=max(start,end-cap); f.seek(start)
        if start:
            f.seek(start-1); prev=f.read(1)
            if prev!=b'\n': f.readline(end-start)
        data=f.read(max(0,end-f.tell())); cut=data.rfind(b'\n')+1
        dst.write(data[:cut]); return f.tell()-len(data)+cut
    if old is not None and old!=inode:
        for candidate in pathlib.Path(log).parent.glob(pathlib.Path(log).name+'*'):
            try:
                with candidate.open('rb') as rotated:
                    r=os.fstat(rotated.fileno())
                    if r.st_ino==old:
                        take(rotated,min(off,r.st_size),r.st_size); break
            except OSError: continue
        off=0
    elif old is None: off=max(0,size-first)
    elif off>size: off=0
    pos=take(current,off,size)
    print(inode,pos)
PY_LOG
    ) || return 1
}
filter_public_ips() {
    python3 -c 'import sys,ipaddress
seen=set()
for l in sys.stdin:
 try:
  a=ipaddress.ip_address(l.strip()); a=getattr(a,"ipv4_mapped",None) or a
  if not a.is_global or a.is_multicast or a.is_reserved: continue
  if a not in seen: seen.add(a); print(a)
 except ValueError: pass'
}
extract_ips() {
    awk '{print $4}' | sed -E 's/^(tcp|udp)://; s/:[0-9]+$//; s/^\[|\]$//g' | filter_public_ips
}

# Берём исходящие к локальному серверу соединения из conntrack в исходном
# направлении. Это дополнение к raw-capture, а не единственный источник:
# краткие попытки могут исчезнуть из conntrack до следующего запуска cron.
extract_conntrack_ips() {
    local local_addrs="$TMP_DIR/local.addrs" dump="$TMP_DIR/conntrack.dump"
    ip -o -4 addr show | awk '{split($4, a, "/"); print a[1]}' > "$local_addrs"
    ip -o -6 addr show | awk '{split($4, a, "/"); print a[1]}' >> "$local_addrs"
    : > "$dump"
    conntrack -L -f ipv4 >> "$dump" 2>/dev/null || { log "[WARN] Не удалось прочитать conntrack IPv4" >&2; return 1; }
    conntrack -L -f ipv6 >> "$dump" 2>/dev/null || { log "[WARN] Не удалось прочитать conntrack IPv6" >&2; return 1; }
    awk '
        NR == FNR { local_ip[tolower($1)] = 1; next }
        {
            src = ""; dst = ""
            for (i = 1; i <= NF; i++) {
                if (src == "" && $i ~ /^src=/) src = substr($i, 5)
                if (dst == "" && $i ~ /^dst=/) dst = substr($i, 5)
            }
            if (src != "" && tolower(dst) in local_ip && !(tolower(src) in local_ip)) print src
        }
    ' "$local_addrs" "$dump" | filter_public_ips
}

# Наборы собирают IP каждого входящего пакета, а не только установленных
# соединений или обращений к Xray. Сканируем без flush, чтобы новые пакеты
# не терялись между снимком и очисткой. Устаревшие элементы удалит timeout.
extract_seen_ips() {
    ipset save "$SEEN4" | awk '$1 == "add" {print $3}' || return 1
    ipset save "$SEEN6" | awk '$1 == "add" {print $3}'
}

# ------------------------------------------------------------------
# Правила iptables (только режим iptables). В режиме ufw правила лежат
# в before.rules и ссылаются на наборы по имени.
# ------------------------------------------------------------------
# В режиме conntrack DROP выполняем только после conntrack и DNAT:
# INPUT — прямые входящие подключения, FORWARD — DNAT-подключения.
# Ответы на исходящие SNAT-соединения имеют направление REPLY и не блокируются.
filter_rule_args() {
    local family="$1" chain="$2" ban wl
    if [ "$family" = 4 ]; then ban="$BAN4"; wl="$WL4"; else ban="$BAN6"; wl="$WL6"; fi
    FILTER_ARGS=(-m conntrack --ctdir ORIGINAL)
    [ "$chain" = FORWARD ] && FILTER_ARGS+=(--ctstate DNAT)
    FILTER_ARGS+=(-m set --match-set "$ban" src -m set ! --match-set "$wl" src -j DROP)
    OLD_FILTER_ARGS=("${FILTER_ARGS[@]}")
    FILTER_ARGS=("${FILTER_ARGS[@]:0:${#FILTER_ARGS[@]}-2}" -m comment --comment NLB-Filter -j DROP)
}

remove_filter_rules() {
    local cmd fam chain
    for cmd in iptables ip6tables; do
        [ "$cmd" = iptables ] && fam=4 || fam=6
        for chain in INPUT FORWARD; do
            filter_rule_args "$fam" "$chain"
            while "$cmd" -t filter -C "$chain" "${FILTER_ARGS[@]}" 2>/dev/null; do
                "$cmd" -t filter -D "$chain" "${FILTER_ARGS[@]}" || return 1
            done
            while "$cmd" -t filter -C "$chain" "${OLD_FILTER_ARGS[@]}" 2>/dev/null; do
                "$cmd" -t filter -D "$chain" "${OLD_FILTER_ARGS[@]}" || return 1
            done
        done
    done
}

ensure_iptables_rules() {
    local cmd fam chain ban wl
    for cmd in iptables ip6tables; do
        [ "$cmd" = iptables ] && fam=4 || fam=6
        for chain in INPUT FORWARD; do
            filter_rule_args "$fam" "$chain"
            "$cmd" -t filter -C "$chain" "${FILTER_ARGS[@]}" 2>/dev/null || \
                "$cmd" -t filter -I "$chain" 1 "${FILTER_ARGS[@]}" || return 1
            while "$cmd" -t filter -C "$chain" "${OLD_FILTER_ARGS[@]}" 2>/dev/null; do
                "$cmd" -t filter -D "$chain" "${OLD_FILTER_ARGS[@]}" || return 1
            done
        done
    done
    # Только собственные правила, определённые по уникальному имени ipset.
    for cmd in iptables ip6tables; do
        if [ "$cmd" = iptables ]; then ban="$BAN4"; wl="$WL4"; else ban="$BAN6"; wl="$WL6"; fi
        while "$cmd" -t raw -C PREROUTING -m set --match-set "$ban" src -j DROP 2>/dev/null; do
            "$cmd" -t raw -D PREROUTING -m set --match-set "$ban" src -j DROP || return 1
        done
        while "$cmd" -t raw -C PREROUTING -m set --match-set "$ban" src -m set ! --match-set "$wl" src -j DROP 2>/dev/null; do
            "$cmd" -t raw -D PREROUTING -m set --match-set "$ban" src -m set ! --match-set "$wl" src -j DROP || return 1
        done
    done
    return 0
}
ensure_ufw_rules() {
    local cmd fam chain base
    for cmd in iptables ip6tables; do
        if [ "$cmd" = iptables ]; then fam=4; base=ufw-before; else fam=6; base=ufw6-before; fi
        # Не активируем UFW и не изменяем политики автоматически.
        for chain in INPUT FORWARD; do
            filter_rule_args "$fam" "$chain"
            "$cmd" -t filter -C "$base-${chain,,}" "${FILTER_ARGS[@]}" 2>/dev/null || \
                "$cmd" -t filter -I "$base-${chain,,}" 1 "${FILTER_ARGS[@]}" || return 1
        done
    done
}

# Отдельный сборщик видит источники любых входящих TCP/UDP/ICMP и других
# IP-пакетов, в том числе при неудачном рукопожатии и без записи в access.log.
# NEW/ORIGINAL исключают ответы на исходящие соединения самого сервера.
# Пропускаем уже известные, заблокированные и внесённые в whitelist адреса.
source_rule_args() {
    local fam="$1"
    if [ "$fam" = "4" ]; then
        RULE_ARGS=(-m conntrack --ctstate NEW --ctdir ORIGINAL -m set ! --match-set "$BAN4" src -m set ! --match-set "$WL4" src \
                   -m set ! --match-set "$OK4" src -m set ! --match-set "$SEEN4" src \
                   -j SET --add-set "$SEEN4" src)
    else
        RULE_ARGS=(-m conntrack --ctstate NEW --ctdir ORIGINAL -m set ! --match-set "$BAN6" src -m set ! --match-set "$WL6" src \
                   -m set ! --match-set "$OK6" src -m set ! --match-set "$SEEN6" src \
                   -j SET --add-set "$SEEN6" src)
    fi
}

remove_source_rules() {
    local cmd fam
    for cmd in iptables ip6tables; do
        [ "$cmd" = "iptables" ] && fam=4 || fam=6
        source_rule_args "$fam"
        while "$cmd" -t mangle -C PREROUTING "${RULE_ARGS[@]}" 2>/dev/null; do
            "$cmd" -t mangle -D PREROUTING "${RULE_ARGS[@]}" || return 1
        done
    done
}

ensure_source_rules() {
    local cmd fam
    if [ "$SOURCE_MODE" != "conntrack" ]; then
        remove_source_rules
        return $?
    fi
    create_sets || return 1
    for cmd in iptables ip6tables; do
        [ "$cmd" = "iptables" ] && fam=4 || fam=6
        source_rule_args "$fam"
        if ! "$cmd" -t mangle -C PREROUTING "${RULE_ARGS[@]}" 2>/dev/null; then
            "$cmd" -t mangle -I PREROUTING 1 "${RULE_ARGS[@]}" || return 1
        fi
    done
}

# ------------------------------------------------------------------
# Подкоманды
# ------------------------------------------------------------------
cmd_import_bans() {  # stdin: адреса старых банов, по одному в строке
    local n=0 ip rc
    create_sets || return 1
    while read -r ip; do
        ip="${ip%/32}"; ip="${ip%/128}"
        # Старый скрипт банил только одиночные адреса; сети (с другим префиксом) не переносим
        [ -z "$ip" ] || [[ "$ip" == */* ]] && continue
        sets_for "$ip"
        set_contains "$S_WL" "$ip"; rc=$?; [ "$rc" = 0 ] && continue; [ "$rc" = 1 ] || return 1
        set_contains "$S_BAN" "$ip"; rc=$?; [ "$rc" = 0 ] && continue; [ "$rc" = 1 ] || return 1
        ipset add "$S_BAN" "$ip" timeout "$BAN_TTL" || return 1
        n=$((n + 1))
    done
    save_sets || return 1
    echo "$n"
}

# Пакетно исключаем адреса из ban/ok и ограничиваем размер очереди.
# Подсети whitelist проверяем через ipset только перед классификацией,
# чтобы сохранить корректную обработку IPv4 и IPv6.
filter_candidates_batch() {
    local input="$1" output="$2" known="$TMP_DIR/known-ips" set
    : > "$known" || return 1
    if [ "$(wc -l < "$input")" -le 32 ]; then
        awk 'NF && !seen[$0]++' "$input" | while IFS= read -r ip; do
            sets_for "$ip"
            set_contains "$S_BAN" "$ip"; rc=$?; [ "$rc" = 0 ] && continue; [ "$rc" = 1 ] || exit 1
            set_contains "$S_OK" "$ip"; rc=$?; [ "$rc" = 0 ] && continue; [ "$rc" = 1 ] || exit 1
            set_contains "$S_WL" "$ip"; rc=$?; [ "$rc" = 0 ] && continue; [ "$rc" = 1 ] || exit 1
            printf '%s\n' "$ip"
        done | awk -v limit="$MAX_PENDING" 'NR<=limit {print} NR>limit {d++} END{if(d) print "[WARN] Лимит очереди: " d > "/dev/stderr"}' > "$output"
        return $?
    fi
    for set in "$BAN4" "$BAN6" "$OK4" "$OK6"; do
        ipset save "$set" | awk '$1 == "add" {print $3}' >> "$known" || return 1
    done
    filter_public_ips < "$known" > "$TMP_DIR/known.normalized" || return 1
    mv "$TMP_DIR/known.normalized" "$known" || return 1
    for set in "$WL4" "$WL6"; do ipset save "$set" > "$TMP_DIR/$set.wl" || return 1; done
    python3 - "$input" "$TMP_DIR/$WL4.wl" "$TMP_DIR/$WL6.wl" "$TMP_DIR/candidates.no-wl" <<'PY_BATCH_WL'
import sys,ipaddress
src,v4,v6,out=sys.argv[1:]; masks={4:{},6:{}}
for path in (v4,v6):
    for line in open(path):
        parts=line.split()
        if parts and parts[0]=='add':
            n=ipaddress.ip_network(parts[2],strict=False)
            masks[n.version].setdefault(n.prefixlen,set()).add(int(n.network_address) >> (n.max_prefixlen-n.prefixlen))
with open(out,'w') as f:
    for line in open(src):
        a=ipaddress.ip_address(line.strip()); x=int(a)
        if not any((x >> (a.max_prefixlen-p)) in nets for p,nets in masks[a.version].items()): print(a,file=f)
PY_BATCH_WL
    [ $? = 0 ] || return 1
    awk -v limit="$MAX_PENDING" '
        FILENAME == ARGV[1] { known[$1] = 1; next }
        NF && !($1 in known) && !seen[$1]++ {
            if (n < limit) { print $1; n++ }
            else dropped++
        }
        END { if (dropped) printf "[INFO] Лимит очереди: отброшено адресов: %d\n", dropped > "/dev/stderr" }
    ' "$known" "$TMP_DIR/candidates.no-wl" > "$output"
}

# ------------------------------------------------------------------
# Равномерное расходование квоты API для обоих режимов источника IP.
# Накопление: 1000 запросов за 86400 секунд, не более двух в запасе.
# Суточный счётчик дополнительно защищает от превышения 1000 запросов.
# Состояние сохраняется до запроса: ошибки и перезапуски не дают
# повторно потратить ту же квоту. Файл общий для xray и conntrack.
# ------------------------------------------------------------------
load_api_limits() {
    local now day
    now=$(date +%s)
    day=$(date -u +%Y%m%d)
    API_LAST="$now"
    API_CREDIT=86400
    API_DAY="$day"
    API_USED=0
    API_IPAPI_LAST=0
    API_IPAPI_BLOCK_UNTIL=0
    if [ -r "$API_LIMIT_STATE" ]; then
        read -r API_LAST API_CREDIT API_DAY API_USED API_IPAPI_LAST API_IPAPI_BLOCK_UNTIL < "$API_LIMIT_STATE"
    fi
    [[ "$API_LAST" =~ ^[0-9]+$ ]] || API_LAST="$now"
    [[ "$API_CREDIT" =~ ^[0-9]+$ ]] || API_CREDIT=0
    [[ "$API_USED" =~ ^[0-9]+$ ]] || API_USED=0
    [[ "$API_IPAPI_LAST" =~ ^[0-9]{1,12}$ ]] || API_IPAPI_LAST=0
    [[ "$API_IPAPI_BLOCK_UNTIL" =~ ^[0-9]{1,12}$ ]] || API_IPAPI_BLOCK_UNTIL=0
    if [ "$API_DAY" != "$day" ]; then
        API_DAY="$day"
        API_USED=0
    fi
    # Если системное время сдвинулось назад, кредит не увеличиваем.
    if [ "$now" -gt "$API_LAST" ]; then
        API_CREDIT=$((API_CREDIT + (now - API_LAST) * PROXYCHECK_DAILY_LIMIT))
        [ "$API_CREDIT" -gt 172800 ] && API_CREDIT=172800
    fi
    API_LAST="$now"
}

save_api_limits() {
    printf '%s %s %s %s %s %s\n' "$API_LAST" "$API_CREDIT" "$API_DAY" "$API_USED" "$API_IPAPI_LAST" "$API_IPAPI_BLOCK_UNTIL" > "$TMP_DIR/api.state" || return 1
    atomic_write "$TMP_DIR/api.state" "$API_LIMIT_STATE" 600
}

reserve_api_request() {
    local now day pause
    now=$(date +%s)
    day=$(date -u +%Y%m%d)
    if [ "$API_DAY" != "$day" ]; then
        API_DAY="$day"
        API_USED=0
    fi
    if [ "$now" -gt "$API_LAST" ]; then
        API_CREDIT=$((API_CREDIT + (now - API_LAST) * PROXYCHECK_DAILY_LIMIT))
        [ "$API_CREDIT" -gt 172800 ] && API_CREDIT=172800
    fi
    API_LAST="$now"
    [ "$now" -ge "$API_IPAPI_BLOCK_UNTIL" ] || return 1
    [ "$API_USED" -lt "$PROXYCHECK_DAILY_LIMIT" ] || return 1
    [ "$API_CREDIT" -ge 86400 ] || return 1
    # Не превышаем 45 запросов/мин к ip-api: интервал минимум 2 с.
    pause=$((IPAPI_MIN_INTERVAL - (now - API_IPAPI_LAST)))
    if [ "$pause" -gt 0 ]; then sleep "$pause"; fi
    now=$(date +%s)
    API_LAST="$now"
    API_IPAPI_LAST="$now"
    API_CREDIT=$((API_CREDIT - 86400))
    API_USED=$((API_USED + 1))
    save_api_limits || return 2
    return 0
}

cmd_update() {
    local chunk="$TMP_DIR/chunk" cand="$TMP_DIR/cand" pend_new="$TMP_DIR/pend.new"
    local ip processed=0 banned=0 total=0 quota_exhausted=0 now stamp failed=0 rc
    load_api_limits
    restore_sets || return 1
    refresh_whitelist || return 1
    if [ "$MODE" = iptables ]; then ensure_iptables_rules || return 1; else ensure_ufw_rules || return 1; fi
    if [ "$SOURCE_MODE" = conntrack ]; then
        ensure_source_rules || return 1
        extract_seen_ips > "$TMP_DIR/seen" || return 1
        : > "$TMP_DIR/ct"
        now=$(date +%s); stamp=$(stat -c %Y "$CT_STAMP" 2>/dev/null || echo 0)
        if ((now-stamp>=CONNTRACK_INTERVAL)); then
            if extract_conntrack_ips > "$TMP_DIR/ct"; then touch "$CT_STAMP" || return 1
            else : > "$TMP_DIR/ct"; fi
        fi
        { [ ! -s "$PENDING" ] || cat "$PENDING"; cat "$TMP_DIR/seen" "$TMP_DIR/ct"; } | filter_public_ips > "$cand" || return 1
    else
        read_new_log "$chunk" || return 1
        { [ ! -s "$PENDING" ] || cat "$PENDING"; extract_ips < "$chunk"; } | filter_public_ips > "$cand" || return 1
    fi
    local filtered="$TMP_DIR/filtered"
    filter_candidates_batch "$cand" "$filtered" || return 1
    # Сначала сохраняем очередь. При аварии после этого адреса не теряются.
    atomic_write "$filtered" "$PENDING" 600 || return 1
    : > "$pend_new" || return 1
    while read -r ip <&3; do
        sets_for "$ip"; total=$((total + 1))
        set_contains "$S_WL" "$ip"; rc=$?; [ "$rc" = 0 ] && continue; [ "$rc" = 1 ] || return 1
        if [ "$quota_exhausted" -eq 1 ]; then echo "$ip" >> "$pend_new" || return 1; continue; fi
        reserve_api_request; rc=$?
        if [ "$rc" -ne 0 ]; then
            [ "$rc" -ne 2 ] || { log '[ERROR] Не удалось сохранить API-квоту'; failed=1; }
            quota_exhausted=1; echo "$ip" >> "$pend_new" || return 1; continue
        fi
        processed=$((processed + 1))
        if ! classify_ip "$ip"; then echo "$ip" >> "$pend_new" || return 1; failed=1; continue; fi
        set_contains "$S_WL" "$ip"; rc=$?; [ "$rc" = 0 ] && continue; [ "$rc" = 1 ] || return 1
        touch "$SAVE_DIRTY" || return 1
        case "$VERDICT" in
            block) if ipset add -exist "$S_BAN" "$ip" timeout "$BAN_TTL"; then banned=$((banned + 1)); else failed=1; echo "$ip" >> "$pend_new" || return 1; continue; fi ;;
            mobile) ipset add -exist "$S_OK" "$ip" timeout "$OK_TTL" || { failed=1; echo "$ip" >> "$pend_new" || return 1; continue; } ;;
            *) ipset add -exist "$S_OK" "$ip" timeout "$ERR_TTL" || { failed=1; echo "$ip" >> "$pend_new" || return 1; continue; } ;;
        esac
        DIRTY=1
    done 3< "$filtered"
    if [ "$DIRTY" -eq 1 ] || [ -e "$SAVE_DIRTY" ] || [ ! -s "$SAVE_FILE" ]; then save_sets || return 1; fi
    atomic_write "$pend_new" "$PENDING" 600 || return 1
    if [ "$SOURCE_MODE" = xray ] && [ -n "$NEW_STATE" ]; then
        printf '%s\n' "$NEW_STATE" > "$TMP_DIR/log.state" && atomic_write "$TMP_DIR/log.state" "$LOG_STATE" 600 || return 1
    fi
    [ "$processed" -eq 0 ] || dlog "[INFO] проверено адресов: $processed, забанено: $banned, в очереди: $(wc -l < "$PENDING")"
    return "$failed"
}

verify_rules() {
    local set cmd fam base chain live
    live=$(ipset list -n) || return 1
    for set in $ALL_SETS; do grep -qx "$set" <<< "$live" || return 1; done
    for cmd in iptables ip6tables; do
        if [ "$cmd" = iptables ]; then fam=4; base=ufw-before; else fam=6; base=ufw6-before; fi
        for chain in INPUT FORWARD; do
            filter_rule_args "$fam" "$chain"
            if [ "$MODE" = ufw ]; then "$cmd" -t filter -C "$base-${chain,,}" "${FILTER_ARGS[@]}" || return 1
            else "$cmd" -t filter -C "$chain" "${FILTER_ARGS[@]}" || return 1; fi
        done
        if [ "$SOURCE_MODE" = conntrack ]; then
            source_rule_args "$fam"
            "$cmd" -t mangle -C PREROUTING "${RULE_ARGS[@]}" || return 1
        fi
    done
    [ -s "$SAVE_FILE" ] && [ -f "$WL_APPLIED" ] && [ "$(cat "$WL_APPLIED")" = "$(sha256sum "$WHITELIST_FILE" | awk '{print $1}')" ] || return 1
    split_cidrs "$WHITELIST_FILE" "$TMP_DIR/expected4" "$TMP_DIR/expected6" 8 16 || return 1
    for set in "$WL4" "$WL6"; do
        ipset save "$set" | awk '$1=="add" {print $3}' > "$TMP_DIR/verify.$set" || return 1
    done
    split_cidrs "$TMP_DIR/verify.$WL4" "$TMP_DIR/actual4" "$TMP_DIR/unexpected6" 8 16 || return 1
    split_cidrs "$TMP_DIR/verify.$WL6" "$TMP_DIR/unexpected4" "$TMP_DIR/actual6" 8 16 || return 1
    [ ! -s "$TMP_DIR/unexpected4" ] && [ ! -s "$TMP_DIR/unexpected6" ] || return 1
    for fam in 4 6; do
        sort -u "$TMP_DIR/expected$fam" > "$TMP_DIR/expected.sorted" && sort -u "$TMP_DIR/actual$fam" > "$TMP_DIR/actual.sorted" || return 1
        cmp -s "$TMP_DIR/expected.sorted" "$TMP_DIR/actual.sorted" || return 1
    done
}

case "$CMD" in
    update)       cmd_update ;;
    restore)      restore_sets && {
                      if [ -f "$WHITELIST_FILE" ]; then apply_whitelist || exit 1; fi
                      save_sets
                  } ;;
    whitelist)    restore_sets && refresh_whitelist force && save_sets ;;
    ensure-rules)        create_sets && ensure_iptables_rules ;;
    verify)              verify_rules ;;
    remove-filter-rules) remove_filter_rules ;;
    ensure-source-rules) create_sets && ensure_source_rules ;;
    reset-source-rules)  create_sets && remove_source_rules && ensure_source_rules ;;
    import-bans)         cmd_import_bans ;;
    *) echo "Использование: $0 [update|restore|whitelist|ensure-rules|ensure-source-rules|reset-source-rules|import-bans|verify]"; exit 1 ;;
esac
UPDATER_EOF

bash -n "$WORK_DIR/updater" && atomic_write "$WORK_DIR/updater" "$S" 700 || exit 1

# ------------------------------------------------------------
# Служба, которая создаёт наборы до загрузки файрвола. Без неё правила
# с --match-set не загрузятся после ребута (iptables-restore падает
# целиком, если набора ещё нет).
# ------------------------------------------------------------
cat << EOF > "$WORK_DIR/unit"
[Unit]
Description=Create and restore NLB ipsets before firewall
DefaultDependencies=no
After=local-fs.target
Before=network-pre.target ufw.service netfilter-persistent.service iptables.service ip6tables.service
Wants=network-pre.target
Conflicts=shutdown.target
Before=shutdown.target
[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=$S restore
ExecStartPost=$S ensure-source-rules

[Install]
WantedBy=multi-user.target
EOF

atomic_write "$WORK_DIR/unit" /etc/systemd/system/nlb-ipset.service 644 || exit 1
run_with_progress 'Обновление systemd' systemctl daemon-reload || exit 1
systemctl enable nlb-ipset.service >/dev/null 2>&1 || exit 1

# ------------------------------------------------------------
# Первый запуск: наборы, whitelist, перенос старых банов.
# Старые правила пока не трогаем.
# ------------------------------------------------------------
"$S" restore || exit 1
echo -e "${B_CYAN}[INFO]${NC} Загрузка whitelist..."
"$S" whitelist || exit 1
# Начинаем собирать входящие IP до первой классификации и настройки UFW.
if ! "$S" ensure-source-rules; then
    echo -e "${B_RED}[ERROR]${NC} Не удалось подключить сбор входящих IP в mangle/PREROUTING."
    exit 1
fi
collect_legacy_bans() {
    python3 - /etc/ufw/user.rules /etc/ufw/user6.rules <<'PY_LEGACY_UFW'
import sys, pathlib, ipaddress, shlex
plain='NLB-Block'; hx=plain.encode().hex(); addresses=[]
for name in sys.argv[1:]:
    p=pathlib.Path(name)
    if not p.exists(): continue
    active=False; rules=[]
    def flush():
        if not active: return
        if not rules: raise ValueError('NLB tuple without a rule')
        for rule in rules:
            if len(rule)!=6 or rule[0]!='-A' or rule[1] not in ('ufw-user-input','ufw6-user-input') or rule[2]!='-s' or rule[4:]!=['-j','DROP']:
                raise ValueError('Ambiguous NLB rule')
            a=ipaddress.ip_network(rule[3],strict=False)
            if a.prefixlen!=a.max_prefixlen: raise ValueError('NLB network rule')
            addresses.append(str(a.network_address))
    for l in p.read_text().splitlines():
        if l.startswith('### tuple ###') or not l.strip() or l.startswith('### END RULES ###') or l=='COMMIT':
            flush(); active=l.startswith('### tuple ###') and (plain in l or hx in l.lower()); rules=[]
        elif active and l.startswith('-A '): rules.append(shlex.split(l))
    flush()
for a in dict.fromkeys(addresses): print(a)
PY_LEGACY_UFW
}

remove_legacy_ufw_nlb() {
    [ "${MIGRATE_UFW:-0}" = 1 ] || return 0
    local plain="NLB-Block" hex f tmp="$WORK_DIR/ufw.user"
    hex=$(printf '%s' "$plain" | od -An -tx1 | tr -d ' \n')
    for f in /etc/ufw/user.rules /etc/ufw/user6.rules; do
        [ -f "$f" ] || continue
        awk -v plain="$plain" -v hex="$hex" '
            /^### tuple ###/ {skip=(index(tolower($0),hex)||index($0,plain)); if(skip) next}
            /^$/ || /^### END RULES ###/ || /^COMMIT$/ {skip=0}
            !skip {print}
        ' "$f" > "$tmp" || return 1
        atomic_write "$tmp" "$f" "$(stat -c %a "$f")" || return 1
    done
}

warn_legacy_raw_rules() {
    local cmd rules
    for cmd in iptables ip6tables; do
        rules=$("$cmd" -t raw -S PREROUTING) || return 1
        if grep -Eq '^-A PREROUTING -s [^ ]+ -j DROP$' <<< "$rules"; then
            echo "[!] $cmd: неоднозначные старые raw DROP оставлены без изменений" >&2
        fi
    done
}

remove_set_raw_rules() {
    local cmd ban wl
    for cmd in iptables ip6tables; do
        if [ "$cmd" = "iptables" ]; then
            ban="$BAN4"; wl="nlb_wl_v4"
        else
            ban="$BAN6"; wl="nlb_wl_v6"
        fi
        while "$cmd" -t raw -C PREROUTING -m set --match-set "$ban" src -j DROP 2>/dev/null; do
            "$cmd" -t raw -D PREROUTING -m set --match-set "$ban" src -j DROP || return 1
        done
        while "$cmd" -t raw -C PREROUTING -m set --match-set "$ban" src -m set ! --match-set "$wl" src -j DROP 2>/dev/null; do
            "$cmd" -t raw -D PREROUTING -m set --match-set "$ban" src -m set ! --match-set "$wl" src -j DROP || return 1
        done
    done
}

MIGRATE_UFW=1
if ! collect_legacy_bans > "$IMPORT_FILE"; then
    MIGRATE_UFW=0; : > "$IMPORT_FILE"
    echo '[!] Старые UFW-правила неоднозначны, автоматическое удаление отключено.' >&2
fi
# Если хотя бы одна старая запись не является одиночным IP, сохраняем старые правила.
if ! python3 - "$IMPORT_FILE" <<'PY_LEGACY'
import ipaddress,sys
for line in open(sys.argv[1]):
    n=ipaddress.ip_network(line.strip(),strict=False)
    if n.prefixlen!=n.max_prefixlen: sys.exit(1)
PY_LEGACY
then
    MIGRATE_UFW=0
    echo '[!] Старые UFW-правила неоднозначны, автоматическое удаление отключено.' >&2
    : > "$IMPORT_FILE"
fi
IMPORTED=$("$S" import-bans < "$IMPORT_FILE") || exit 1
[ "${IMPORTED:-0}" -gt 0 ] && echo -e "${B_CYAN}[INFO]${NC} Перенесено старых банов в ipset: $IMPORTED (срок бана: $((BAN_TTL / 86400)) сут.)"


# ------------------------------------------------------------
# UFW: before.rules
# ------------------------------------------------------------
strip_block() {
    awk -v name="$2" '
      $0=="# --- " name ": begin ---" {if(inblock) exit 1; inblock=1; next}
      $0=="# --- " name ": end ---" {if(!inblock) exit 1; inblock=0; next}
      !inblock {print}
      END {if(inblock) exit 1}
    ' "$1" > "$3"
}
setup_ipset_block_ufw() {
    echo -e "${B_CYAN}[INFO]${NC} Подключение набора NLB к UFW (before.rules)..."
    local f chain forward set whitelist tmp extra forward_rule
    for f in /etc/ufw/before.rules /etc/ufw/before6.rules; do
        [ -f "$f" ] || continue
        if [[ "$f" == *before6.rules ]]; then
            chain="ufw6-before-input"; forward="ufw6-before-forward"; set="nlb_ban_v6"; whitelist="nlb_wl_v6"
        else
            chain="ufw-before-input"; forward="ufw-before-forward"; set="nlb_ban_v4"; whitelist="nlb_wl_v4"
        fi
        local src="$WORK_DIR/ufw.src"
        # Границы блока должны быть парными; чужие строки не редактируем.
        strip_block "$f" NLB-IPSet "$src" || return 1
        extra='-m conntrack --ctdir ORIGINAL '
        forward_rule="-A $forward -m conntrack --ctdir ORIGINAL --ctstate DNAT -m set --match-set $set src -m set ! --match-set $whitelist src -m comment --comment NLB-Filter -j DROP"
        tmp="$WORK_DIR/ufw.new"
        awk -v chain="$chain" -v set="$set" -v whitelist="$whitelist" -v extra="$extra" -v forward_rule="$forward_rule" '
            /^\*filter$/ {in_filter=1}
            in_filter && !done && (/^-A / || /^COMMIT$/) {
                print "# --- NLB-IPSet: begin ---"
                print "-A " chain " " extra "-m set --match-set " set " src -m set ! --match-set " whitelist " src -m comment --comment NLB-Filter -j DROP"
                print forward_rule; print "# --- NLB-IPSet: end ---"; done=1
            }
            {print}
            /^COMMIT$/ {in_filter=0}
            END {if(!done) exit 1}
        ' "$src" > "$tmp" || return 1
        atomic_write "$tmp" "$f" "$(stat -c %a "$f")" || return 1
    done
}

# В режиме conntrack UFW хранит отдельную секцию mangle в before.rules.
# Удаляем только свою секцию, прочие пользовательские правила не меняем.
setup_source_ufw() {
    local f seen ban wl ok tmp line
    for f in /etc/ufw/before.rules /etc/ufw/before6.rules; do
        [ -f "$f" ] || continue
        strip_block "$f" NLB-Source "$WORK_DIR/ufw.strip" || return 1
        atomic_write "$WORK_DIR/ufw.strip" "$f" "$(stat -c %a "$f")" || return 1
        [ "$SOURCE_MODE" = "conntrack" ] && [ "$MODE" = ufw ] || continue
        if [[ "$f" == *before6.rules ]]; then
            seen="nlb_seen_v6"; ban="nlb_ban_v6"; wl="nlb_wl_v6"; ok="nlb_ok_v6"
        else
            seen="nlb_seen_v4"; ban="nlb_ban_v4"; wl="nlb_wl_v4"; ok="nlb_ok_v4"
        fi
        line="-A PREROUTING -m conntrack --ctstate NEW --ctdir ORIGINAL -m set ! --match-set $ban src -m set ! --match-set $wl src -m set ! --match-set $ok src -m set ! --match-set $seen src -j SET --add-set $seen src"
        tmp="$WORK_DIR/ufw.source"
        if grep -q '^\*mangle$' "$f"; then
            # Если mangle уже есть, дополняем существующую таблицу, не меняя
            # её политики, пользовательские цепочки и правила.
            awk -v rule="$line" '
                /^\*mangle$/ { in_mangle = 1 }
                in_mangle && !done && (/^-A / || /^COMMIT$/) {
                    print "# --- NLB-Source: begin ---"
                    print rule
                    print "# --- NLB-Source: end ---"
                    done = 1
                }
                { print }
                in_mangle && /^COMMIT$/ { in_mangle = 0 }
                END {if(!done) exit 1}
            ' "$f" > "$tmp" || return 1
        else
            {
                echo "# --- NLB-Source: begin ---"
                echo "*mangle"
                echo ":PREROUTING ACCEPT [0:0]"
                echo "$line"
                echo "COMMIT"
                echo "# --- NLB-Source: end ---"
                cat "$f"
            } > "$tmp"
        fi
        atomic_write "$tmp" "$f" "$(stat -c %a "$f")" || { rm -f "$tmp"; return 1; }
        rm -f "$tmp"
    done
}

remove_ipset_block_ufw() {
    local f
    for f in /etc/ufw/before.rules /etc/ufw/before6.rules; do
        [ -f "$f" ] || continue
        strip_block "$f" NLB-IPSet "$WORK_DIR/ufw.strip" || return 1
        atomic_write "$WORK_DIR/ufw.strip" "$f" "$(stat -c %a "$f")" || return 1
    done
}

ufw_is_active() {
    ufw status 2>/dev/null | grep -q "^Status: active"
}

if [ "$MODE" = ufw ]; then
    remove_legacy_ufw_nlb || exit 1
    setup_ipset_block_ufw && setup_source_ufw || exit 1
    run_with_progress 'Перезагрузка UFW' ufw reload || exit 1
    warn_legacy_raw_rules || exit 1
    remove_set_raw_rules || exit 1
    "$S" remove-filter-rules || exit 1
    "$S" reset-source-rules || exit 1
    systemctl enable ufw || exit 1
else
    "$S" ensure-rules || exit 1
    warn_legacy_raw_rules || exit 1
    remove_legacy_ufw_nlb && remove_ipset_block_ufw && setup_source_ufw || exit 1
    "$S" reset-source-rules || exit 1
    mkdir -p /etc/iptables || exit 1
    iptables-save > "$WORK_DIR/rules.v4" && ip6tables-save > "$WORK_DIR/rules.v6" || exit 1
    iptables-restore -w 10 --test < "$WORK_DIR/rules.v4" && ip6tables-restore -w 10 --test < "$WORK_DIR/rules.v6" || exit 1
    atomic_write "$WORK_DIR/rules.v4" /etc/iptables/rules.v4 600 && atomic_write "$WORK_DIR/rules.v6" /etc/iptables/rules.v6 600 || exit 1
    systemctl enable netfilter-persistent || exit 1
fi

# Cron: удаляем только прежнюю команду NLB, сохраняем остальные задания.
C_JOB="$CRON_SCHEDULE $S >> /var/log/nlb_update.log 2>&1"
awk -v path="$S" '!( $0 !~ /^[[:space:]]*#/ && index($0,path) && $0 ~ /nlb_update\.log/ )' "$BACKUP_DIR/crontab" > "$WORK_DIR/crontab" || exit 1
printf '%s\n' "$C_JOB" >> "$WORK_DIR/crontab" || exit 1
crontab "$WORK_DIR/crontab" || exit 1
if [ -f /etc/systemd/system/nlb-update.service ]; then
    systemctl disable nlb-update.service || exit 1
    rm -f /etc/systemd/system/nlb-update.service || exit 1
    systemctl daemon-reload || exit 1
fi
# Проверяем обе семьи, реальные правила, whitelist, сохранение, службы и cron.
"$S" verify || exit 1
systemctl is-enabled --quiet nlb-ipset.service || exit 1
systemctl is-active --quiet cron && systemctl is-enabled --quiet cron || { echo "[ERROR] cron не активен или не включён в автозагрузку" >&2; exit 1; }
crontab -l > "$WORK_DIR/cron.verify" && grep -Fxq "$C_JOB" "$WORK_DIR/cron.verify" || exit 1
if [ "$MODE" = ufw ]; then ufw_is_active && systemctl is-enabled --quiet ufw || exit 1
else systemctl is-enabled --quiet netfilter-persistent || exit 1; fi
# Первая классификация после подтверждения работоспособности миграции.
# При ошибке не откатываем исправный файрвол из-за временной сетевой проблемы.
if ! "$S" update || ! "$S" verify; then
    echo "[!] Миграция подтверждена, но первый цикл updater или повторная проверка завершились ошибкой. Снимок: $BACKUP_DIR" >&2
    trap 'rm -rf -- "$WORK_DIR"' EXIT
    exit 1
fi
printf '\nNLB успешно настроен: источник %s, интеграция %s.\n' "$SOURCE_MODE" "$MODE"
rm -rf --one-file-system -- "$BACKUP_DIR" || { echo '[ERROR] Не удалена временная копия' >&2; exit 1; }
printf 'Конфиг: %s\nWhitelist: %s\nЛокальные дополнения: /usr/local/etc/nlb_whitelist.local.txt\nUpdater: %s\nЛоги: /var/log/nlb_update.log, /var/log/nlb_decisions.log\n' "$CONF" "$WHITELIST_TARGET" "$S"
