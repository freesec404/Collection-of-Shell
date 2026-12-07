cat > /root/ubuntu-mirror.sh <<'SCRIPT'
#!/usr/bin/env bash
set -Eeuo pipefail

# ==================================================
# Ubuntu 26.04.1 LTS 一键更换 USTC 国内镜像源
# Codename: resolute
# 支持: DEB822 / sources.list / *.list
# 自动清除: CD-ROM / 旧 Ubuntu 官方源 / 旧 USTC 源
# 保留: 第三方 PPA 和其他软件仓库
# 不备份、不执行系统升级
# ==================================================

# 必须使用 root
if [[ $EUID -ne 0 ]]; then
    echo "请使用 root 权限运行此脚本"
    exit 1
fi

# 读取系统信息
source /etc/os-release

CODENAME="${UBUNTU_CODENAME:-${VERSION_CODENAME:-}}"
ARCH="$(dpkg --print-architecture)"

echo "=========================================="
echo " Ubuntu 国内镜像源自动配置"
echo "=========================================="

echo "系统版本: ${PRETTY_NAME}"
echo "系统代号: ${CODENAME}"
echo "系统架构: ${ARCH}"

# 检查系统版本
if [[ "${ID}" != "ubuntu" ]]; then
    echo "错误：当前系统不是 Ubuntu"
    exit 1
fi

if [[ "${VERSION_ID}" != "26.04" || "${CODENAME}" != "resolute" ]]; then
    echo "错误：此脚本专用于 Ubuntu 26.04.x"
    exit 1
fi

# 根据 CPU 架构选择镜像地址
case "$ARCH" in
    amd64|i386)
        MIRROR="https://mirrors.ustc.edu.cn/ubuntu"
        ;;
    arm64|armhf|powerpc|ppc64el|s390x)
        MIRROR="https://mirrors.ustc.edu.cn/ubuntu-ports"
        ;;
    *)
        echo "错误：暂不支持当前架构：$ARCH"
        exit 1
        ;;
esac

KEYRING="/usr/share/keyrings/ubuntu-archive-keyring.gpg"

if [[ ! -f "$KEYRING" ]]; then
    echo "错误：Ubuntu 官方密钥文件不存在：$KEYRING"
    exit 1
fi

echo "国内镜像: $MIRROR"
echo

# ==================================================
# 第一步：清理旧 Ubuntu 源和 CD-ROM 源
# ==================================================

echo "[1/4] 清理旧软件源..."

python3 - <<'PY'
from pathlib import Path
import re

base = Path("/etc/apt")
source_dir = base / "sources.list.d"

files = [base / "sources.list"]

for pattern in ("*.list", "*.sources"):
    files.extend(sorted(source_dir.glob(pattern)))

# Ubuntu 官方仓库、USTC 旧配置及安装光盘源
def should_remove(value):
    value = value.lower()

    patterns = [
        r"file:/+cdrom",
        r"cdrom:",
        r"https?://(?:[a-z0-9-]+\.)?"
        r"(?:archive|security|ports|old-releases)\.ubuntu\.com"
        r"(?::[0-9]+)?(?:/|$)",
        r"https?://mirrors\.ustc\.edu\.cn/ubuntu(?:-ports)?(?:/|$)",
    ]

    return any(re.search(p, value) for p in patterns)


def get_deb822_uris(block):
    fields = {}
    current = None

    for line in block.splitlines():
        if not line.strip() or line.lstrip().startswith("#"):
            continue

        if line.startswith((" ", "\t")):
            if current:
                fields[current] += " " + line.strip()
            continue

        if ":" in line:
            key, value = line.split(":", 1)
            current = key.strip().lower()
            fields[current] = value.strip()

    return fields.get("uris", "")


seen = set()
removed = 0

for path in files:
    if not path.is_file():
        continue

    real = path.resolve()

    # 防止 sources.list 与 .sources 指向同一文件时重复修改
    if real in seen:
        continue

    seen.add(real)

    try:
        text = real.read_text(encoding="utf-8")
    except Exception as e:
        print(f"[跳过] {path}: {e}")
        continue

    # 自动判断 DEB822 格式
    deb822 = (
        real.suffix == ".sources"
        or bool(re.search(
            r"(?m)^(Types|URIs|Suites|Components):",
            text,
            re.IGNORECASE
        ))
    )

    if deb822:
        blocks = re.split(r"\n[ \t]*\n+", text)
        kept = []

        for block in blocks:
            if not block.strip():
                continue

            uris = get_deb822_uris(block)

            if should_remove(uris):
                removed += 1
                continue

            kept.append(block.rstrip())

        new_text = "\n\n".join(kept)
        if new_text:
            new_text += "\n"

    else:
        kept = []

        for line in text.splitlines():
            active = line.split("#", 1)[0]

            if active.strip() and should_remove(active):
                removed += 1
                continue

            kept.append(line)

        new_text = "\n".join(kept)

        if text.endswith("\n"):
            new_text += "\n"

    if new_text != text:
        real.write_text(new_text, encoding="utf-8")
        print(f"[清理] {path}")

print(f"旧软件源及 CD-ROM 条目清理数量：{removed}")
PY

# ==================================================
# 第二步：创建标准 Ubuntu DEB822 国内镜像源
# ==================================================

echo
echo "[2/4] 写入 Ubuntu 26.04 国内镜像源..."

mkdir -p /etc/apt/sources.list.d

cat > /etc/apt/sources.list.d/ubuntu-ustc.sources <<EOF
Types: deb
URIs: ${MIRROR}
Suites: ${CODENAME} ${CODENAME}-updates ${CODENAME}-backports
Components: main restricted universe multiverse
Signed-By: ${KEYRING}

Types: deb
URIs: ${MIRROR}
Suites: ${CODENAME}-security
Components: main restricted universe multiverse
Signed-By: ${KEYRING}
EOF

chmod 644 /etc/apt/sources.list.d/ubuntu-ustc.sources

# ==================================================
# 第三步：检查配置
# ==================================================

echo
echo "[3/4] 检查国内镜像配置..."

cat /etc/apt/sources.list.d/ubuntu-ustc.sources

echo
echo "检查是否仍然存在活动 CD-ROM 软件源..."

if python3 - <<'PY'
from pathlib import Path
import re
import sys

base = Path("/etc/apt")
files = [base / "sources.list"]
d = base / "sources.list.d"

for pattern in ("*.list", "*.sources"):
    files.extend(d.glob(pattern))

seen = set()
found = False

for p in files:
    if not p.is_file():
        continue

    real = p.resolve()
    if real in seen:
        continue
    seen.add(real)

    text = real.read_text(errors="replace")

    # 检查活动配置，不检查注释
    for line in text.splitlines():
        active = line.split("#", 1)[0]

        if re.search(r"(?i)(file:/+cdrom|cdrom:)", active):
            print(f"[警告] {p}: {line}")
            found = True

if found:
    sys.exit(1)
PY
then
    echo "CD-ROM 软件源检查通过"
else
    echo "错误：仍然存在 CD-ROM 配置，请检查上方提示"
    exit 1
fi

# ==================================================
# 第四步：清理缓存并更新软件包索引
# ==================================================

echo
echo "[4/4] 更新 APT 软件包索引..."

apt-get clean
apt-get update

echo
echo "=========================================="
echo " Ubuntu 26.04 国内镜像源配置完成！"
echo "=========================================="

echo
echo "镜像地址: ${MIRROR}"
echo "系统代号: ${CODENAME}"
echo "系统架构: ${ARCH}"
echo
echo "已配置仓库:"
echo "  main"
echo "  restricted"
echo "  universe"
echo "  multiverse"
echo "  updates"
echo "  security"
echo "  backports"
echo
echo "未启用 proposed 预发布仓库。"
echo "第三方 PPA 保持原样。"
echo
echo "验证命令: apt update"
echo "=========================================="

SCRIPT

chmod +x /root/ubuntu-mirror.sh

bash /root/ubuntu-mirror.sh