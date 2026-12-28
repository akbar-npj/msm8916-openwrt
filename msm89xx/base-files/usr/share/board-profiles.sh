#!/bin/sh
# Generated from msm89xx/boards/*.json by scripts/board-profiles.py.
# Do not edit by hand.

# Resolve a board profile by its compatible string and board_name.
board_profile_load() {
    BP_NAME=''
    BP_DEVICE=''
    BP_MODEL=''
    BP_DTS=''
    BP_COMPATIBLES=''
    BP_FEATURES=''
    BP_GPT_SECTORS=''
    BP_GPT_RECOVERY=''
    BP_HOSTNAME=''
    BP_BOOT_KEY_KIND=''
    BP_BOOT_KEY_GPIO=''
    BP_BOOT_KEY_ACTIVE_LOW=''
    BP_BOOT_FAILOVER=''
    BP_KEEP_STOCK_SBL1_RPM=''
    case "$1" in
        'hmuf02v5,250605v0s'|'hmu05,250605v0s')
            BP_NAME='hmuf02v5'
            BP_DEVICE='generic-hmuf02v5'
            BP_MODEL='HMUF02-V5'
            BP_DTS='msm8916-generic-hmuf02v5'
            BP_COMPATIBLES='hmuf02v5,250605v0s hmu05,250605v0s'
            BP_FEATURES='qcom_time sim_hotplug'
            BP_GPT_SECTORS='7634944'
            BP_GPT_RECOVERY='1'
            BP_HOSTNAME='hmuf02v5'
            BP_BOOT_KEY_KIND='none'
            BP_BOOT_KEY_GPIO=''
            BP_BOOT_KEY_ACTIVE_LOW='0'
            BP_BOOT_FAILOVER='fastboot'
            BP_KEEP_STOCK_SBL1_RPM='0'
            return 0
            ;;
        'jz0145,v33')
            BP_NAME='jz0145'
            BP_DEVICE='generic-jz0145'
            BP_MODEL='JZ0145'
            BP_DTS='msm8916-generic-jz0145'
            BP_COMPATIBLES='jz0145,v33'
            BP_FEATURES='qmi_raw voice'
            BP_GPT_SECTORS='7569408'
            BP_GPT_RECOVERY='1'
            BP_HOSTNAME='jz0145'
            BP_BOOT_KEY_KIND='none'
            BP_BOOT_KEY_GPIO=''
            BP_BOOT_KEY_ACTIVE_LOW='0'
            BP_BOOT_FAILOVER='fastboot'
            BP_KEEP_STOCK_SBL1_RPM='0'
            return 0
            ;;
        'jz02,generic')
            BP_NAME='jz02'
            BP_DEVICE='generic-jz02'
            BP_MODEL='JZ02 4G LTE MiFi'
            BP_DTS='msm8916-generic-jz02'
            BP_COMPATIBLES='jz02,generic'
            BP_FEATURES='battery sim_select'
            BP_GPT_SECTORS='7634944'
            BP_GPT_RECOVERY='1'
            BP_HOSTNAME='jz02'
            BP_BOOT_KEY_KIND='none'
            BP_BOOT_KEY_GPIO=''
            BP_BOOT_KEY_ACTIVE_LOW='0'
            BP_BOOT_FAILOVER='fastboot'
            BP_KEEP_STOCK_SBL1_RPM='0'
            return 0
            ;;
        'jz08c-v50,generic')
            BP_NAME='jz08c-v50'
            BP_DEVICE='generic-jz08c-v50'
            BP_MODEL='JZ08C V50 4G LTE MiFi'
            BP_DTS='msm8916-generic-jz08c-v50'
            BP_COMPATIBLES='jz08c-v50,generic'
            BP_FEATURES='battery lcd sim_hotplug'
            BP_GPT_SECTORS='7634944'
            BP_GPT_RECOVERY='1'
            BP_HOSTNAME='jz08c-v50'
            BP_BOOT_KEY_KIND='none'
            BP_BOOT_KEY_GPIO=''
            BP_BOOT_KEY_ACTIVE_LOW='0'
            BP_BOOT_FAILOVER='fastboot'
            BP_KEEP_STOCK_SBL1_RPM='0'
            return 0
            ;;
        'mf601stc-v02,generic')
            BP_NAME='mf601stc-v02'
            BP_DEVICE='generic-mf601stc-v02'
            BP_MODEL='MF601STC_V02'
            BP_DTS='msm8916-generic-mf601stc-v02'
            BP_COMPATIBLES='mf601stc-v02,generic'
            BP_FEATURES='battery lcd qmi_raw'
            BP_GPT_SECTORS='7634944'
            BP_GPT_RECOVERY='1'
            BP_HOSTNAME='mf601stc-v02'
            BP_BOOT_KEY_KIND='edl'
            BP_BOOT_KEY_GPIO='34'
            BP_BOOT_KEY_ACTIVE_LOW='1'
            BP_BOOT_FAILOVER='recovery'
            BP_KEEP_STOCK_SBL1_RPM='1'
            return 0
            ;;
        'mf800b,generic')
            BP_NAME='mf800b'
            BP_DEVICE='generic-mf800b'
            BP_MODEL='MF800B'
            BP_DTS='msm8916-generic-mf800b'
            BP_COMPATIBLES='mf800b,generic'
            BP_FEATURES='battery'
            BP_GPT_SECTORS='7634944'
            BP_GPT_RECOVERY='1'
            BP_HOSTNAME='mf800b'
            BP_BOOT_KEY_KIND='recovery'
            BP_BOOT_KEY_GPIO='102'
            BP_BOOT_KEY_ACTIVE_LOW='1'
            BP_BOOT_FAILOVER='fastboot'
            BP_KEEP_STOCK_SBL1_RPM='0'
            return 0
            ;;
        'mf800b-lcd,generic')
            BP_NAME='mf800b-lcd'
            BP_DEVICE='generic-mf800b-lcd'
            BP_MODEL='MF800B-LCD 4G MiFi'
            BP_DTS='msm8916-generic-mf800b-lcd'
            BP_COMPATIBLES='mf800b-lcd,generic'
            BP_FEATURES='battery lcd modem_autoconnect'
            BP_GPT_SECTORS='7634944'
            BP_GPT_RECOVERY='1'
            BP_HOSTNAME='mf800b-lcd'
            BP_BOOT_KEY_KIND='recovery'
            BP_BOOT_KEY_GPIO='23'
            BP_BOOT_KEY_ACTIVE_LOW='1'
            BP_BOOT_FAILOVER='fastboot'
            BP_KEEP_STOCK_SBL1_RPM='0'
            return 0
            ;;
        'mifib-v12,generic')
            BP_NAME='mifib-v12'
            BP_DEVICE='generic-mifib-v12'
            BP_MODEL='HM-MIFIB-V12'
            BP_DTS='msm8916-generic-mifib-v12'
            BP_COMPATIBLES='mifib-v12,generic'
            BP_FEATURES='battery sim_hotplug voice'
            BP_GPT_SECTORS='7634944'
            BP_GPT_RECOVERY='1'
            BP_HOSTNAME='mifib-v12'
            BP_BOOT_KEY_KIND='recovery'
            BP_BOOT_KEY_GPIO='102'
            BP_BOOT_KEY_ACTIVE_LOW='1'
            BP_BOOT_FAILOVER='fastboot'
            BP_KEEP_STOCK_SBL1_RPM='0'
            return 0
            ;;
        'mifid,generic')
            BP_NAME='mifid'
            BP_DEVICE='generic-mifid'
            BP_MODEL='HM-MIFIB-V18'
            BP_DTS='msm8916-generic-mifid'
            BP_COMPATIBLES='mifid,generic'
            BP_FEATURES='battery lcd qmi_raw sim_hotplug voice'
            BP_GPT_SECTORS='7634944'
            BP_GPT_RECOVERY='1'
            BP_HOSTNAME='mifid'
            BP_BOOT_KEY_KIND='none'
            BP_BOOT_KEY_GPIO=''
            BP_BOOT_KEY_ACTIVE_LOW='0'
            BP_BOOT_FAILOVER='fastboot'
            BP_KEEP_STOCK_SBL1_RPM='0'
            return 0
            ;;
        'uf02,250605v0s')
            BP_NAME='uf02'
            BP_DEVICE='generic-uf02'
            BP_MODEL='UF02 (250605 V0S)'
            BP_DTS='msm8916-generic-uf02'
            BP_COMPATIBLES='uf02,250605v0s'
            BP_FEATURES=''
            BP_GPT_SECTORS='7569408'
            BP_GPT_RECOVERY='0'
            BP_HOSTNAME='uf02'
            BP_BOOT_KEY_KIND='none'
            BP_BOOT_KEY_GPIO=''
            BP_BOOT_KEY_ACTIVE_LOW='0'
            BP_BOOT_FAILOVER='fastboot'
            BP_KEEP_STOCK_SBL1_RPM='0'
            return 0
            ;;
        'uf896,v1.1')
            BP_NAME='uf896'
            BP_DEVICE='generic-uf896'
            BP_MODEL='UF896 (v1.1)'
            BP_DTS='msm8916-generic-uf896'
            BP_COMPATIBLES='uf896,v1.1'
            BP_FEATURES='modem_factory_mode_fix qmi_utils'
            BP_GPT_SECTORS='7569408'
            BP_GPT_RECOVERY='0'
            BP_HOSTNAME='uf896'
            BP_BOOT_KEY_KIND='none'
            BP_BOOT_KEY_GPIO=''
            BP_BOOT_KEY_ACTIVE_LOW='0'
            BP_BOOT_FAILOVER='fastboot'
            BP_KEEP_STOCK_SBL1_RPM='0'
            return 0
            ;;
        'ufi001b,250605v0s')
            BP_NAME='ufi001b'
            BP_DEVICE='generic-ufi001b'
            BP_MODEL='UFI001B'
            BP_DTS='msm8916-generic-ufi001b'
            BP_COMPATIBLES='ufi001b,250605v0s'
            BP_FEATURES=''
            BP_GPT_SECTORS='7569408'
            BP_GPT_RECOVERY='0'
            BP_HOSTNAME='ufi001b'
            BP_BOOT_KEY_KIND='none'
            BP_BOOT_KEY_GPIO=''
            BP_BOOT_KEY_ACTIVE_LOW='0'
            BP_BOOT_FAILOVER='fastboot'
            BP_KEEP_STOCK_SBL1_RPM='0'
            return 0
            ;;
        'ufi003,mb-v02')
            BP_NAME='ufi003'
            BP_DEVICE='generic-ufi003-mb-v02'
            BP_MODEL='UFI003 MB V02'
            BP_DTS='msm8916-generic-ufi003_mb_v02'
            BP_COMPATIBLES='ufi003,mb-v02'
            BP_FEATURES='voice'
            BP_GPT_SECTORS='7634944'
            BP_GPT_RECOVERY='0'
            BP_HOSTNAME='ufi003'
            BP_BOOT_KEY_KIND='none'
            BP_BOOT_KEY_GPIO=''
            BP_BOOT_KEY_ACTIVE_LOW='0'
            BP_BOOT_FAILOVER='fastboot'
            BP_KEEP_STOCK_SBL1_RPM='0'
            return 0
            ;;
        'yiming,uz801-v3')
            BP_NAME='uz801'
            BP_DEVICE='yiming-uz801v3'
            BP_MODEL='uz801v3'
            BP_DTS='msm8916-yiming-uz801v3'
            BP_COMPATIBLES='yiming,uz801-v3'
            BP_FEATURES=''
            BP_GPT_SECTORS='7569408'
            BP_GPT_RECOVERY='0'
            BP_HOSTNAME='yiming'
            BP_BOOT_KEY_KIND='none'
            BP_BOOT_KEY_GPIO=''
            BP_BOOT_KEY_ACTIVE_LOW='0'
            BP_BOOT_FAILOVER='fastboot'
            BP_KEEP_STOCK_SBL1_RPM='0'
            return 0
            ;;
    esac
    return 1
}
