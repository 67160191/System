#!/usr/bin/env bash
# ==============================================================================
# Script Name   : user_manager.sh
# Description   : จัดการผู้ใช้และกลุ่มบน Linux (เพิ่ม/ลบรายคนและแบบกลุ่ม,
#                 สร้างรหัสผ่านอัตโนมัติ, บันทึกไฟล์ข้อมูล และส่งอีเมลแจ้งผู้ใช้)
# Compatibility : Ubuntu/Debian, RHEL/CentOS/AlmaLinux/Rocky Linux
# ==============================================================================

set -uo pipefail

# ----------------------------- Configuration ----------------------------------
DEFAULT_SHELL="/bin/bash"
PASSWORD_LENGTH=14
FORCE_CHANGE_PASS="true"       # true = บังคับให้ผู้ใช้เปลี่ยนรหัสผ่านเมื่อ Login ครั้งแรก
OUTPUT_FILE="./created_users_$(date +%Y%m%d_%H%M%S).txt"
LOG_FILE="/var/log/user_manager.log"
MAIL_SUBJECT="Your Linux Account Credentials"
MAIL_FROM=""                   # ตัวเลือกเสริม เช่น admin@example.com (ใช้กับ msmtp/sendmail)

# ----------------------------- Helper Functions -------------------------------
check_root() {
    if [[ "${EUID}" -ne 0 ]]; then
        echo "[ERROR] กรุณารันสคริปต์นี้ด้วยสิทธิ์ root หรือ sudo" >&2
        exit 1
    fi
}

log_action() {
    local level="$1"
    local message="$2"
    local ts
    ts="$(date '+%Y-%m-%d %H:%M:%S')"
    printf '[%s] [%s] %s\n' "$ts" "$level" "$message" >> "$LOG_FILE"
}

trim() {
    local var="$*"
    var="${var//$'\r'/}"
    var="${var#"${var%%[![:space:]]*}"}"
    var="${var%"${var##*[![:space:]]}"}"
    printf '%s' "$var"
}

validate_username() {
    local u="$1"
    [[ "$u" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]]
}

validate_groupname() {
    local g="$1"
    [[ "$g" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]]
}

validate_email() {
    local e="$1"
    [[ "$e" =~ ^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$ ]]
}

rand_char_from() {
    local charset="$1"
    local buf=""
    while [[ -z "$buf" ]]; do
        buf="$(head -c 256 /dev/urandom | LC_ALL=C tr -dc "$charset")"
    done
    printf '%s' "${buf:0:1}"
}

generate_password() {
    local length="${1:-$PASSWORD_LENGTH}"
    (( length < 8 )) && length=8

    # รับประกันว่ามีตัวพิมพ์ใหญ่ พิมพ์เล็ก ตัวเลข และอักขระพิเศษอย่างน้อยอย่างละ 1 ตัว
    local pass=""
    pass+="$(rand_char_from 'A-Z')"
    pass+="$(rand_char_from 'a-z')"
    pass+="$(rand_char_from '0-9')"
    pass+="$(rand_char_from '@#%_-')"

    while (( ${#pass} < length )); do
        pass+="$(head -c 256 /dev/urandom | LC_ALL=C tr -dc 'A-Za-z0-9@#%_-')"
    done
    pass="${pass:0:$length}"

    if command -v shuf >/dev/null 2>&1; then
        printf '%s' "$pass" | fold -w1 | shuf | tr -d '\n'
    else
        printf '%s' "$pass"
    fi
}

# ------------------------ Save Credentials to File ----------------------------
save_user_record() {
    local username="$1"
    local fullname="$2"
    local password="$3"

    if [[ ! -f "$OUTPUT_FILE" ]]; then
        ( umask 077 && touch "$OUTPUT_FILE" )
        printf '%-20s | %-30s | %s\n' "USERNAME" "FULLNAME" "PASSWORD" >> "$OUTPUT_FILE"
        printf '%s\n' "----------------------------------------------------------------------" >> "$OUTPUT_FILE"
    fi
    chmod 600 "$OUTPUT_FILE"
    printf '%-20s | %-30s | %s\n' "$username" "$fullname" "$password" >> "$OUTPUT_FILE"
}

# ------------------------------ Email Function --------------------------------
send_user_email() {
    local username="$1"
    local fullname="$2"
    local password="$3"
    local email="$4"

    if ! validate_email "$email"; then
        echo "  [WARN] รูปแบบอีเมลไม่ถูกต้อง ข้ามการส่งเมล: ${email:-<ว่าง>}"
        log_action "WARN" "Skip email for ${username}: invalid email '${email}'"
        return 1
    fi

    local host_name
    host_name="$(hostname -f 2>/dev/null || hostname)"

    local body
    read -r -d '' body <<EOF || true
เรียน คุณ${fullname}

บัญชีผู้ใช้ระบบ Linux ของคุณบนเครื่อง ${host_name} ถูกสร้างเรียบร้อยแล้ว

  Username : ${username}
  Password : ${password}

หมายเหตุ: เพื่อความปลอดภัย กรุณาเปลี่ยนรหัสผ่านทันทีเมื่อเข้าสู่ระบบครั้งแรก

หากพบปัญหาการใช้งาน กรุณาติดต่อผู้ดูแลระบบ
EOF

    local encoded_subject="$MAIL_SUBJECT"
    if command -v base64 >/dev/null 2>&1; then
        encoded_subject="=?UTF-8?B?$(printf '%s' "$MAIL_SUBJECT" | base64 | tr -d '\n')?="
    fi

    local from_header=""
    [[ -n "$MAIL_FROM" ]] && from_header="From: ${MAIL_FROM}"$'\n'

    if command -v mail >/dev/null 2>&1; then
        if printf '%s\n' "$body" | mail -s "$MAIL_SUBJECT" "$email"; then
            echo "  [MAIL] ส่งอีเมลไปยัง ${email} สำเร็จ (via mail)"
            log_action "INFO" "Email sent to ${email} for user ${username}"
            return 0
        fi
    elif command -v mailx >/dev/null 2>&1; then
        if printf '%s\n' "$body" | mailx -s "$MAIL_SUBJECT" "$email"; then
            echo "  [MAIL] ส่งอีเมลไปยัง ${email} สำเร็จ (via mailx)"
            log_action "INFO" "Email sent to ${email} for user ${username}"
            return 0
        fi
    elif command -v msmtp >/dev/null 2>&1; then
        if printf '%sTo: %s\nSubject: %s\nContent-Type: text/plain; charset=UTF-8\n\n%s\n' \
            "$from_header" "$email" "$encoded_subject" "$body" | msmtp -t; then
            echo "  [MAIL] ส่งอีเมลไปยัง ${email} สำเร็จ (via msmtp)"
            log_action "INFO" "Email sent to ${email} for user ${username}"
            return 0
        fi
    elif command -v sendmail >/dev/null 2>&1; then
        if printf '%sTo: %s\nSubject: %s\nContent-Type: text/plain; charset=UTF-8\n\n%s\n' \
            "$from_header" "$email" "$encoded_subject" "$body" | sendmail -t; then
            echo "  [MAIL] ส่งอีเมลไปยัง ${email} สำเร็จ (via sendmail)"
            log_action "INFO" "Email sent to ${email} for user ${username}"
            return 0
        fi
    else
        echo "  [WARN] ไม่พบคำสั่งส่งอีเมล (mail, mailx, msmtp หรือ sendmail) ในระบบ"
        log_action "ERROR" "No mail client found for sending email to ${email}"
        return 1
    fi

    echo "  [ERROR] ส่งอีเมลไปยัง ${email} ไม่สำเร็จ"
    log_action "ERROR" "Failed to send email to ${email} for user ${username}"
    return 1
}

# ----------------------------- Group Management -------------------------------
add_group() {
    local group_name="${1:-}"
    local gid="${2:-}"

    if [[ -z "$group_name" ]]; then
        read -r -p "ระบุชื่อกลุ่มที่ต้องการสร้าง: " group_name
        group_name="$(trim "$group_name")"
        read -r -p "ระบุ GID (เว้นว่างให้ระบบกำหนดอัตโนมัติ): " gid
        gid="$(trim "$gid")"
    fi

    if ! validate_groupname "$group_name"; then
        echo "[ERROR] ชื่อกลุ่มไม่ถูกต้อง: '$group_name' (ใช้ได้เฉพาะ a-z, 0-9, _, - และขึ้นต้นด้วยตัวอักษรหรือ _)"
        return 1
    fi

    if getent group "$group_name" >/dev/null 2>&1; then
        echo "[INFO] กลุ่ม '$group_name' มีอยู่แล้วในระบบ"
        return 0
    fi

    local cmd=(groupadd)
    if [[ -n "$gid" ]]; then
        if [[ "$gid" =~ ^[0-9]+$ ]] && (( gid >= 1000 )); then
            cmd+=(-g "$gid")
        else
            echo "[ERROR] GID ต้องเป็นตัวเลขและมีค่าตั้งแต่ 1000 ขึ้นไป"
            return 1
        fi
    fi
    cmd+=("$group_name")

    if "${cmd[@]}"; then
        echo "[OK] สร้างกลุ่ม '$group_name' สำเร็จ"
        log_action "INFO" "Group created: ${group_name}${gid:+ (GID: $gid)}"
        return 0
    else
        echo "[ERROR] ไม่สามารถสร้างกลุ่ม '$group_name' ได้"
        log_action "ERROR" "Failed to create group: ${group_name}"
        return 1
    fi
}

# ------------------------- Core User Creation Helper --------------------------
create_user_account() {
    local username="$1"
    local fullname="$2"
    local group="$3"
    local password="$4"
    local email="$5"
    local send_mail="${6:-false}"

    if ! validate_username "$username"; then
        echo "[ERROR] ชื่อผู้ใช้ไม่ถูกต้อง: '$username'"
        log_action "ERROR" "Invalid username: ${username}"
        return 1
    fi

    if id "$username" >/dev/null 2>&1; then
        echo "[SKIP] ผู้ใช้ '$username' มีอยู่แล้วในระบบ"
        log_action "WARN" "Skipped existing user: ${username}"
        return 1
    fi

    local useradd_cmd=(useradd -m -s "$DEFAULT_SHELL" -c "$fullname")
    if [[ -n "$group" ]]; then
        if ! validate_groupname "$group"; then
            echo "[ERROR] ชื่อกลุ่มไม่ถูกต้องสำหรับ '$username': '$group'"
            return 1
        fi
        if ! getent group "$group" >/dev/null 2>&1; then
            add_group "$group" || return 1
        fi
        useradd_cmd+=(-G "$group")
    fi
    useradd_cmd+=("$username")

    if ! "${useradd_cmd[@]}"; then
        echo "[ERROR] สร้างผู้ใช้ '$username' ไม่สำเร็จ"
        log_action "ERROR" "useradd failed for: ${username}"
        return 1
    fi

    # ตั้งรหัสผ่านผ่าน stdin เพื่อไม่ให้รหัสผ่านปรากฏใน process list (ps)
    if ! printf '%s:%s\n' "$username" "$password" | chpasswd; then
        echo "[ERROR] ตั้งรหัสผ่านให้ '$username' ไม่สำเร็จ (กำลังลบบัญชีที่สร้างไม่สมบูรณ์)"
        userdel -r "$username" >/dev/null 2>&1 || true
        log_action "ERROR" "chpasswd failed for: ${username} (rolled back)"
        return 1
    fi

    if [[ "$FORCE_CHANGE_PASS" == "true" ]]; then
        chage -d 0 "$username" >/dev/null 2>&1 || true
    fi

    # บันทึก username, fullname และ password ลง text file
    save_user_record "$username" "$fullname" "$password"

    echo "[OK] สร้างผู้ใช้ '$username' (${fullname}) สำเร็จ${group:+ | กลุ่ม: $group}"
    log_action "INFO" "User created: ${username}, fullname='${fullname}', group='${group:-none}'"

    if [[ "$send_mail" == "true" && -n "$email" ]]; then
        send_user_email "$username" "$fullname" "$password" "$email" || true
    fi

    return 0
}

add_single_user() {
    echo "--- เพิ่มผู้ใช้แบบรายคน ---"
    local username fullname group email password password_confirm send_choice="n" send_mail="false"

    read -r -p "Username: " username
    username="$(trim "$username")"
    read -r -p "Full Name: " fullname
    fullname="$(trim "$fullname")"
    read -r -p "Group เสริม (เว้นว่างได้): " group
    group="$(trim "$group")"
    read -r -p "Email (เว้นว่างได้): " email
    email="$(trim "$email")"

    read -r -s -p "Password (เว้นว่างเพื่อให้ระบบสุ่มอัตโนมัติ): " password
    echo ""
    if [[ -z "$password" ]]; then
        password="$(generate_password "$PASSWORD_LENGTH")"
        echo "[INFO] สร้างรหัสผ่านอัตโนมัติเรียบร้อยแล้ว (ตรวจสอบได้ที่ ${OUTPUT_FILE})"
    else
        read -r -s -p "ยืนยัน Password อีกครั้ง: " password_confirm
        echo ""
        if [[ "$password" != "$password_confirm" ]]; then
            echo "[ERROR] รหัสผ่านทั้งสองครั้งไม่ตรงกัน"
            return 1
        fi
    fi

    if [[ -n "$email" ]]; then
        read -r -p "ต้องการส่งข้อมูลทางอีเมลไปที่ ${email} ทันทีหรือไม่? [y/N]: " send_choice
        [[ "${send_choice,,}" == "y" ]] && send_mail="true"
    fi

    if create_user_account "$username" "$fullname" "$group" "$password" "$email" "$send_mail"; then
        echo "[INFO] บันทึกข้อมูลผู้ใช้ไว้ที่: ${OUTPUT_FILE}"
    fi
}

add_bulk_users() {
    echo "--- เพิ่มผู้ใช้หลายคนจากไฟล์ ---"
    local input_file send_choice="n" send_mail="false"
    read -r -p "ระบุ path ของไฟล์ตั้งต้น (รูปแบบ: username,fullname,group,email): " input_file
    input_file="$(trim "$input_file")"

    if [[ ! -f "$input_file" ]]; then
        echo "[ERROR] ไม่พบไฟล์: '$input_file'"
        return 1
    fi

    read -r -p "ต้องการส่ง username/password ทางอีเมลให้ผู้ใช้ทันทีหรือไม่? [y/N]: " send_choice
    [[ "${send_choice,,}" == "y" ]] && send_mail="true"

    local ok_count=0 fail_count=0 line_num=0
    local line raw_user raw_fullname raw_group raw_email username fullname group email password

    while IFS= read -r line || [[ -n "$line" ]]; do
        (( line_num++ ))
        line="${line#$'\xef\xbb\xbf'}"   # ตัด UTF-8 BOM กรณีไฟล์ออกจาก Excel
        line="$(trim "$line")"

        # ข้ามบรรทัดว่างและคอมเมนต์
        [[ -z "$line" || "$line" == \#* ]] && continue

        IFS=',' read -r raw_user raw_fullname raw_group raw_email <<< "$line"
        username="$(trim "${raw_user:-}")"
        fullname="$(trim "${raw_fullname:-}")"
        group="$(trim "${raw_group:-}")"
        email="$(trim "${raw_email:-}")"

        # ข้ามบรรทัดหัวตาราง (Header)
        if [[ "${username,,}" == "username" ]]; then
            continue
        fi

        if [[ -z "$username" || -z "$fullname" ]]; then
            echo "[SKIP] บรรทัด ${line_num}: ข้อมูลไม่ครบ (ต้องมีอย่างน้อย username และ fullname)"
            (( fail_count++ ))
            continue
        fi

        password="$(generate_password "$PASSWORD_LENGTH")"

        if create_user_account "$username" "$fullname" "$group" "$password" "$email" "$send_mail"; then
            if [[ "$send_mail" == "true" && -z "$email" ]]; then
                echo "  [WARN] ไม่มีอีเมลระบุไว้สำหรับ '$username' จึงข้ามการส่งเมล"
            fi
            (( ok_count++ ))
        else
            (( fail_count++ ))
        fi
    done < "$input_file"

    echo ""
    echo "สรุปผลการเพิ่มผู้ใช้แบบกลุ่ม: สำเร็จ ${ok_count} รายการ | ข้าม/ไม่สำเร็จ ${fail_count} รายการ"
    if (( ok_count > 0 )); then
        echo "บันทึกไฟล์ข้อมูลผู้ใช้ (username | fullname | password) ไว้ที่: ${OUTPUT_FILE}"
    fi
}

# ------------------------- Core User Deletion Helper --------------------------
delete_user_account() {
    local username="$1"
    local remove_home="${2:-false}"

    if ! validate_username "$username"; then
        echo "[ERROR] ชื่อผู้ใช้ไม่ถูกต้อง: '$username'"
        return 1
    fi

    if ! id "$username" >/dev/null 2>&1; then
        echo "[SKIP] ไม่พบผู้ใช้ '$username' ในระบบ"
        log_action "WARN" "Delete skipped (not found): ${username}"
        return 1
    fi

    local uid
    uid="$(id -u "$username")"
    if (( uid < 1000 )); then
        echo "[BLOCKED] ไม่อนุญาตให้ลบผู้ใช้ระบบ '$username' (UID=${uid})"
        log_action "WARN" "Blocked deletion of system user: ${username} (UID=${uid})"
        return 1
    fi

    if pgrep -u "$username" >/dev/null 2>&1; then
        echo "[WARN] ผู้ใช้ '$username' ยังมี process ทำงานอยู่ (อาจลบไม่สำเร็จจนกว่าจะ logout หรือปิด process)"
    fi

    local userdel_cmd=(userdel)
    [[ "$remove_home" == "true" ]] && userdel_cmd+=(-r)
    userdel_cmd+=("$username")

    if "${userdel_cmd[@]}"; then
        if [[ "$remove_home" == "true" ]]; then
            echo "[OK] ลบผู้ใช้ '$username' และ home directory สำเร็จ"
        else
            echo "[OK] ลบผู้ใช้ '$username' สำเร็จ (เก็บ home directory ไว้)"
        fi
        log_action "INFO" "User deleted: ${username} (remove_home=${remove_home})"
        return 0
    else
        echo "[ERROR] ลบผู้ใช้ '$username' ไม่สำเร็จ"
        log_action "ERROR" "userdel failed for: ${username}"
        return 1
    fi
}

delete_single_user() {
    echo "--- ลบผู้ใช้แบบรายคน ---"
    local username home_choice confirm remove_home="false"

    read -r -p "ระบุ Username ที่ต้องการลบ: " username
    username="$(trim "$username")"

    if [[ -z "$username" ]]; then
        echo "[ERROR] กรุณาระบุ Username"
        return 1
    fi

    read -r -p "ต้องการลบ Home Directory และ Mail Spool ด้วยหรือไม่? [y/N]: " home_choice
    [[ "${home_choice,,}" == "y" ]] && remove_home="true"

    read -r -p "ยืนยันการลบผู้ใช้ '${username}'? [y/N]: " confirm
    if [[ "${confirm,,}" != "y" ]]; then
        echo "[CANCEL] ยกเลิกการลบผู้ใช้"
        return 0
    fi

    delete_user_account "$username" "$remove_home"
}

delete_bulk_users() {
    echo "--- ลบผู้ใช้หลายคนจากไฟล์ ---"
    local input_file home_choice confirm remove_home="false"
    read -r -p "ระบุ path ของไฟล์รายชื่อ (1 username/บรรทัด หรือใช้ไฟล์ CSV เดิม): " input_file
    input_file="$(trim "$input_file")"

    if [[ ! -f "$input_file" ]]; then
        echo "[ERROR] ไม่พบไฟล์: '$input_file'"
        return 1
    fi

    read -r -p "ต้องการลบ Home Directory และ Mail Spool ของทุกคนในไฟล์ด้วยหรือไม่? [y/N]: " home_choice
    [[ "${home_choice,,}" == "y" ]] && remove_home="true"

    local users_to_delete=()
    local line raw_user username
    while IFS= read -r line || [[ -n "$line" ]]; do
        line="${line#$'\xef\xbb\xbf'}"
        line="$(trim "$line")"
        [[ -z "$line" || "$line" == \#* ]] && continue
        IFS=',' read -r raw_user _ <<< "$line"
        username="$(trim "${raw_user:-}")"
        [[ -z "$username" || "${username,,}" == "username" ]] && continue
        users_to_delete+=("$username")
    done < "$input_file"

    if (( ${#users_to_delete[@]} == 0 )); then
        echo "[INFO] ไม่พบรายชื่อผู้ใช้ในไฟล์ '$input_file'"
        return 0
    fi

    echo "พบผู้ใช้ทั้งหมด ${#users_to_delete[@]} รายการ: ${users_to_delete[*]}"
    read -r -p "ยืนยันการลบผู้ใช้ทั้งหมดข้างต้นหรือไม่? [y/N]: " confirm
    if [[ "${confirm,,}" != "y" ]]; then
        echo "[CANCEL] ยกเลิกการลบผู้ใช้แบบกลุ่ม"
        return 0
    fi

    local ok_count=0 fail_count=0
    for username in "${users_to_delete[@]}"; do
        if delete_user_account "$username" "$remove_home"; then
            (( ok_count++ ))
        else
            (( fail_count++ ))
        fi
    done

    echo ""
    echo "สรุปผลการลบผู้ใช้แบบกลุ่ม: สำเร็จ ${ok_count} รายการ | ข้าม/ไม่สำเร็จ ${fail_count} รายการ"
}

# ---------------------------------- Main Menu ---------------------------------
show_menu() {
    echo ""
    echo "=============================================="
    echo "       Linux User & Group Manager"
    echo "=============================================="
    echo "  1) เพิ่มผู้ใช้แบบรายคน (Add Single User)"
    echo "  2) เพิ่มผู้ใช้หลายคนจากไฟล์ (Bulk Add Users)"
    echo "  3) ลบผู้ใช้แบบรายคน (Delete Single User)"
    echo "  4) ลบผู้ใช้หลายคนจากไฟล์ (Bulk Delete Users)"
    echo "  5) เพิ่มกลุ่มผู้ใช้ (Add Group)"
    echo "  0) ออกจากโปรแกรม (Exit)"
    echo "=============================================="
}

main() {
    check_root
    touch "$LOG_FILE" 2>/dev/null && chmod 600 "$LOG_FILE" 2>/dev/null || true

    local choice
    while true; do
        show_menu
        read -r -p "เลือกเมนู [0-5]: " choice || exit 0
        echo ""
        case "$choice" in
            1) add_single_user ;;
            2) add_bulk_users ;;
            3) delete_single_user ;;
            4) delete_bulk_users ;;
            5) add_group ;;
            0) echo "ออกจากโปรแกรม"; exit 0 ;;
            *) echo "[ERROR] กรุณาเลือกเมนู 0-5 เท่านั้น" ;;
        esac
    done
}

main "$@"