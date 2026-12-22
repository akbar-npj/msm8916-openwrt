# VoLTE on the HM-MIFIB-V18 (mifid) through imsd

Some MSM8916 modem builds start their IMS stack but never ask the AP for the IMS PDN (QMI 770 request `0x20`
never arrives, only `0x23`). The recipe in [IMS_VOLTE.md](IMS_VOLTE.md) cannot work there. This board is one of
them (`HM02_MODEM_V1.0`, `MPSS.DPM.2.0.2.C1-00178`): IMS enabled, hybrid mode on, profile `ims` flagged
(IMCN + P-CSCF via PCO), EFS items correct, `imsdcm` running, and still no `0x20`.

The way around it is to leave the modem's IMS stack alone and run the IMS user agent on the AP:
[`imsd`](https://github.com/koreapyj/imsd) (GPL-3.0). It reads the SIM, brings up the `ims` PDN, registers with
sec-agree/IPsec (TS 33.203), and bridges calls and SMS to SIP clients on the LAN.

```
Linphone (7001..7003) --SIP--> Asterisk --SIP 127.0.0.1:5070--> imsd --IPsec/AMR on wwan1--> operator IMS
                                  ^                                                              |
                                  +------------------- incoming calls (ufi-from-ims) ------------+
        mobile network (ufi-voiced) is the fallback when imsd refuses a call
```

What was checked on the device before choosing this: the network accepts a PDN `ims` opened by ModemManager,
delivers P-CSCF addresses in the PCO, and answers an initial REGISTER with `401` + AKA challenge. So the
network side is fine; only the modem's own IMS stack stays silent.

## What this branch adds

| Part | Where |
| --- | --- |
| `imsd` package (vendored upstream + local changes) | `packages/imsd/` |
| Call audio for mifid (q6voice, DTS include) | `msm89xx/patches/889-*` |
| `imsd` in the mifid image | `msm89xx/image/msm8916.mk` |
| IMS trunk in the Asterisk generator (`ufivoice.main.ims_trunk`) | `packages/ufi-voice/files/ufi-voice-asterisk-apply` |
| VoLTE status and switch in LuCI (*Services, Phone*) | `ufi-voice-status`, `luci-app-ufi-voice` |

### Changes to imsd (see `packages/imsd/mifid-bam-dmux.patch`)

1. **External bearer** (`modem.external_ifname`). A bam-dmux modem has no QMAP/rmnet, which imsd needs to open
   the PDN itself. With this option imsd adopts an interface that ModemManager brought up (`wwan1`) and only
   reads its IPv4 address and MTU. The helper service `imsd-bearer` keeps that bearer (IPv4, APN `ims`) connected
   and puts the address on the interface.
2. **`modem.aka_aid`**. AKA used a hard-coded ISIM AID. A USIM-only SIM needs `A0000000871002`.
3. **`/var/run/imsd/status.json`** written on every registration change, for LuCI and the LCD.

## Configuration

```sh
uci set imsd.general.enabled=1
uci set imsd.modem.external_ifname=wwan1     # the interface of the ims bearer
uci set imsd.modem.ip_type=ipv4              # IPv6 is refused on the ims PDN here
uci set imsd.modem.aka_aid=A0000000871002    # USIM-only card
uci add_list imsd.modem.pcscf=<P-CSCF 1>     # static list (the PCO is not read by this setup)
uci add_list imsd.modem.pcscf=<P-CSCF 2>
uci set imsd.sip.port=5070                   # Asterisk keeps 5060
uci add_list imsd.sip.listen=127.0.0.1
uci commit imsd
uci set ufivoice.main.ims_trunk=1            # Asterisk registers on imsd, calls go there first
uci set ufivoice.main.volte=0                # the modem-side imsdcm is not used
uci commit ufivoice
/usr/sbin/ufi-voice-asterisk-apply && /etc/init.d/asterisk restart
/etc/init.d/imsd-bearer enable; /etc/init.d/imsd enable
```

The P-CSCF addresses come from the operator's PCO. They can be read once with ModemManager in debug mode
(`LOG_LEVEL="DEBUG"` in `/etc/init.d/modemmanager`, then `mmcli -m any --command=AT+CGCONTRDP` while an
`ims` bearer is connected). Keep them out of shared configuration.

## Identity on a USIM-only SIM

Without an ISIM, imsd needs `modem.impi`, `modem.impu` and `modem.domain`. Derive them from the IMSI as in
TS 23.003 (`<IMSI>@ims.mnc<MNC>.mcc<MCC>.3gppnetwork.org`) to register. **Then set `modem.impu` to the first
`P-Associated-URI` the network returned** (it is logged on `REGISTERED`). imsd signs `From` and
`P-Preferred-Identity` of every call and message with `impu`; with the IMSI-derived URI the network answers
`403 ... "Invalid User"` (`Reason: Q.850;cause=21`), while registration itself still succeeds.

## Troubleshooting

| Log line | Meaning |
| --- | --- |
| `external bearer interface has no IPv4 address` | `imsd-bearer` has not brought the bearer up yet; imsd retries |
| `ISIM identity read failed ... SimFileNotFound` | no ISIM on the SIM: set `impi`/`impu`/`domain` and `aka_aid` |
| `AKA failed (card status 0000)` | the AKA ran on the wrong application: check `aka_aid` |
| `no answer from the P-CSCF (protected REGISTER)` | check `ip xfrm` (`ip-full`), the ESP policies, and `wwan1` routing |
| call answered `403 ... Invalid User` | `impu` is not the associated public identity |
| the ModemManager *initial EPS bearer* (also apn `ims`) | it is listed by `mmcli -m any -K` under *initial-bearer*, not under *bearers*; `imsd-bearer` only looks at `bearers.value` |

## Rollback

`uci set ufivoice.main.ims_trunk=0`, run `ufi-voice-asterisk-apply`, restart Asterisk; stop and disable `imsd`
and `imsd-bearer`. Calls then use the mobile network through `ufi-voiced` as before.

## Not verified yet

Incoming VoLTE calls, SMS over IMS (first attempts were rejected with the same identity problem), audio quality in
both directions on a real handset, and behaviour with the operator's other cells. Modem firmware from other boards
does not boot here (`rflte_msm.c: Unable to get rx rsb data`): the RF calibration in `modemst`/`fsg` belongs to the
original image.

## Two IMS stacks, one switch

VoLTE calls and SMS can be registered by either of two stacks. Only one of
them runs at a time; `ims-mode` switches the whole group.

| | modem's own stack | imsd (AP side) |
| --- | --- | --- |
| services | `imsdcm`, `ims-profile`, `ims-profile-watch` | `imsd`, `imsd-bearer` |
| needs | an MCFG profile whose IMS setup fits the SIM | nothing from the modem profile |
| call path | the DSP voice session comes from the modem; the call stays on LTE | calls go through Asterisk and imsd |
| default | yes | no (`imsd.general.enabled=0`) |

```sh
ims-mode status      # what is selected and what is registered
ims-mode modem       # the modem's stack
ims-mode imsd        # imsd (a USIM-only SIM also needs imsd-sim-setup <P-CSCF>)
ims-mode auto        # try the modem's stack, fall back to imsd
```

Use the modem's stack whenever it registers: `ims-mcfg status` (or
`qmicli -d /dev/wwan0qmi0 --imsa-get-ims-registration-status`) has to say
`registered`. If it says `not-registered` while the IMS application service
(qrtr 33) is published, the active MCFG profile has no IMS setup for the
carrier. `ims-mcfg load` uploads a profile that carries IMS and activates it
(the modem restarts, about a minute without data):

```sh
ims-mcfg list                 # the profiles in the modem's PDC store
ims-mcfg load                 # Commercial-Reliance, generic/apac/reliance/commerci
ims-mcfg load PATH            # another profile below /lib/firmware/modem_pr/mcfg/configs/mcfg_sw
ims-mcfg status
```

The Reliance profile is the one a Mobiuz SIM needs on the HM-MIFIB-V18. If no
profile registers, use `ims-mode imsd`.

A call is silent when the board has no voice sound card
(`voicectl: no msm8916 sound card`): the device tree of the board must include
`msm8916-ufi-voice.dtsi` (patch 889 does this for the mifid).
