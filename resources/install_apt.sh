#!/bin/bash
# Installation des dépendances de blea dans un environnement virtuel Python (venv).
# - Format de log et principe repris de plugin-jeemcp (resources/install_apt.sh).
# - Rien n'est installé avec "pip3" au niveau système (compatible Debian 12+ / PEP 668).
# - Le venv est SUPPRIMÉ puis recréé à chaque lancement (relance = environnement propre).
# - Le venv est hors du dossier resources/ : celui-ci est archivé et envoyé aux démons distants.

export PROGRESS_FILE=/tmp/progress_blea.tmp
if [ ! -z $1 ]; then
	PROGRESS_FILE=$1
fi

# Ancien système (sans EXTERNALLY-MANAGED, avant Debian 12) : script d'origine du plugin, inchangé.
# Le venv n'est utilisé que sur les systèmes récents où pip3 système est refusé (PEP 668).
if ! ls /usr/lib/python3*/EXTERNALLY-MANAGED >/dev/null 2>&1; then
	echo "Ancien système détecté (pas de EXTERNALLY-MANAGED) : installation d'origine (resources/install_apt_legacy.sh)"
	exec /bin/bash "$(dirname "${BASH_SOURCE[0]}")/install_apt_legacy.sh" "$@"
fi

VENV=${BLEA_VENV:-/opt/blea-venv}
PYTHON=${VENV}/bin/python3

GLOBAL_ERROR=0
#~ Initialize and ckeck
#----------------------
set -o pipefail  # trace ERR through pipes
set -o errtrace  # trace ERR through 'time command' and other functions

# Vérifie le code retour d'une étape, cumule l'erreur (sans s'arrêter) et met à jour la progression.
CHECK_STATUS(){
	ERROR=$1;
	PROGRESS=$2
	MESS_OK="--> Done without issue detected"
	MESS_ERROR="--> Done with some error detected. Please fix them and relaunch the install"
	if [[ $ERROR -eq 0 ]]; then
		log INFO "${MESS_OK}";
	else
		if [[ $GLOBAL_ERROR -eq 0 ]]; then GLOBAL_ERROR=$ERROR; fi
		log ERROR "${MESS_ERROR}. error code=$ERROR";
	fi
	# Écrit la progression (0-100) SEULEMENT si une valeur est fournie.
	if [[ -n $PROGRESS ]]; then echo $PROGRESS > ${PROGRESS_FILE}; fi
	return $ERROR
}

# Met à jour le fichier de progression (0-100) lu par Jeedom pour la barre.
# À appeler À L'ENTRÉE des étapes longues pour voir la barre monter en continu.
SET_PROGRESS(){
	echo "$1" > ${PROGRESS_FILE}
}

function log (){
	STATUS=$?
	if [[ -z $app_installer_log_level ]]
	then
		typeset loglevel=100
	else
		levelnum $app_installer_log_level
		typeset loglevel=$?
	fi

	levelnum $1
	typeset msglevel=$?

	# Manage Color
	local color_ok="\x1b[32m"
	local color_bad="\x1b[31m"
	local color="${color_bad}"
	if [ "${1}" = "DEBUG" ] || [ "${1}" = "INFO" ] || [ "${1}" = "WARN" ]; then
		color="${color_ok}"
	fi
	local color_reset="\x1b[0m"
	if [[ "${TERM}" != "xterm" ]]; then
		# Don't use colors on pipes or non-recognized terminals
		color=""; color_reset=""
	fi

	if [[ $msglevel -le $loglevel ]]
	then
		echo -e "$(date +"%Y%m%d-%H:%M:%S") ${color}$(printf "[%4s]" ${1})${color_reset} $2"
	fi
	return $STATUS
}

#------------------------------------------------------------------------------
#~ Function usage    : <unix command> | logPipe <LogLevelText>
#~ Function Desc     : E.g. command: echo "HELLO" | logPipe "DEBUG"
#~ Function Desc     : E.g. output : 20160920-16:07:13 [    DEBUG] HELLO
#~ Output parameter  : avec pipefail, le code retour du pipe est celui de la commande qui précède (utiliser $? juste après)
#------------------------------------------------------------------------------
function logPipe {
	while read line ; do
		log "$1" "$line"
	done
	return 0
}

#------------------------------------------------------------------------------
#~ Function usage    : levelnum <LogLevelText>
#~ Function Desc     : return log level value (integer) for a given text
#~ Input parameter   : <loglevelText>: value in {DEBUG|INFO|WARN|<other Text (like "ERROR")>}
#------------------------------------------------------------------------------
function levelnum {
	case $1 in
		DEBUG )
			return 3 ;;
		INFO )
			return 2 ;;
		WARN )
			return 1 ;;
		* )
			return 0 ;;
	esac
	return 0
}

# Termine le script : code retour = première erreur rencontrée (0 si aucune).
function FINISH {
	rm -f ${PROGRESS_FILE}
	# exit (et non return) : l'arrêt anticipé doit réellement stopper le script
	exit $GLOBAL_ERROR
}

touch ${PROGRESS_FILE}
echo 0 > ${PROGRESS_FILE}

log INFO  "======================================================="
log INFO  "=           Dependencies installation STARTED"
log INFO  "======================================================="
log DEBUG  "progress file: $PROGRESS_FILE"
log DEBUG  "Curent dir: $(pwd)"
log DEBUG  "VENV=${VENV}"
log INFO " "
log INFO "=== Update repository references:"
SET_PROGRESS 5
sudo apt-get update 2>&1 |logPipe INFO
CHECK_STATUS $? 10

log INFO " "
log INFO "======== Install linux packages (python3, venv, build tools, bluez):"
SET_PROGRESS 15
# build-essential, libglib2.0-dev et libbluetooth-dev : compilation de bluepy-helper (bluepy) et de pybluez
sudo apt-get install -y python3 python3-dev python3-venv python3-pip build-essential bluetooth bluez libffi-dev libssl-dev libbluetooth-dev libglib2.0-dev git rfkill 2>&1 |logPipe INFO
CHECK_STATUS $? 35

log INFO " "
log INFO "======== Init python virtual environment (${VENV}):"
SET_PROGRESS 40
# Un démon blea qui tourne garde le venv ouvert : on l'arrête avant de le supprimer.
if pgrep -f "blead.py" >/dev/null 2>&1; then
	log INFO "---- Stop running blea daemon:"
	# "[b]lead.py" : le motif ne correspond pas à la ligne de commande de ce pkill (ni de son sudo)
	sudo pkill -f "[b]lead.py" 2>&1 |logPipe INFO
	sleep 2
fi
# Remove old virtual environment if exists (env propre à chaque install)
if [ -d "${VENV}" ]; then
	log INFO "---- Remove old virtual environment:"
	sudo rm -rf ${VENV} 2>&1 |logPipe INFO
	CHECK_STATUS $? 42
fi
log INFO "---- Create virtual environment:"
sudo python3 -m venv ${VENV} 2>&1 |logPipe INFO
CHECK_STATUS $? 45
if [ ! -x ${PYTHON} ]; then
	# Sans venv, aucune des étapes suivantes n'a de sens
	log ERROR "Virtual environment ${VENV} not created: install stopped"
	if [[ $GLOBAL_ERROR -eq 0 ]]; then GLOBAL_ERROR=1; fi
	FINISH
fi

log INFO " "
log INFO "======== Upgrade pip, wheel, setuptools (in venv):"
SET_PROGRESS 50
sudo ${PYTHON} -m pip install --upgrade pip wheel setuptools 2>&1 |logPipe INFO
CHECK_STATUS $? 55

log INFO " "
log INFO "======== Install Python libraries (in venv):"
SET_PROGRESS 60
# Dépendances indispensables au démon (blead.py)
sudo ${PYTHON} -m pip install pyudev pyserial requests numpy pillow pycryptodome 2>&1 |logPipe INFO
CHECK_STATUS $? 70

log INFO " "
log INFO "======== Install Python library 'bluepy' (compile bluepy-helper):"
SET_PROGRESS 72
sudo ${PYTHON} -m pip install bluepy 2>&1 |logPipe INFO
CHECK_STATUS $? 82
if ! sudo find ${VENV} -name bluepy-helper -type f 2>/dev/null | grep -q .; then
	log ERROR "bluepy-helper not found in ${VENV}"
	CHECK_STATUS 1 82
fi

log INFO " "
log INFO "======== Install Python library 'pybluez' (optional):"
SET_PROGRESS 84
# Utilisé seulement par les appareils timebox / pixoo. Ne se compile pas toujours : non bloquant.
sudo ${PYTHON} -m pip install pybluez 2>&1 |logPipe INFO
if [ $? -ne 0 ]; then
	log WARN "pybluez not installed (timebox / pixoo devices unavailable)"
fi
SET_PROGRESS 88

log INFO " "
log INFO "======== Bluetooth adapters:"
sudo rfkill unblock all >/dev/null 2>&1
sudo hciconfig hci0 up >/dev/null 2>&1
sudo hciconfig hci1 up >/dev/null 2>&1
sudo hciconfig hci2 up >/dev/null 2>&1
SET_PROGRESS 90

log INFO " "
log INFO "======== Check python modules (in venv):"
SET_PROGRESS 92
sudo ${PYTHON} -c "import bluepy.btle, serial, pyudev, requests, numpy, PIL; from Crypto.Cipher import AES; print('all modules import OK')" 2>&1 |logPipe INFO
CHECK_STATUS $? 95

log INFO " "
log INFO "======== List python dependencies installed (venv)"
SET_PROGRESS 98
sudo ${PYTHON} -m pip list 2>&1 |egrep -i "bluepy|pybluez|pycryptodome|pyserial|pyudev|requests|numpy|pillow" |logPipe INFO
log INFO  "======================================================="
if [[ $GLOBAL_ERROR -eq 0 ]]; then
	log INFO  "=            Dependencies installation DONE"
else
	log ERROR "=      Dependencies installation DONE WITH ERRORS (code=$GLOBAL_ERROR)"
fi
log INFO  "======================================================="
SET_PROGRESS 100
FINISH
