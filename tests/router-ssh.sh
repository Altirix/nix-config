# A stand-in for ssh in router.nix. It answers the router's two exports from $routerExport (router-export.rsc) as the
# router sends them, each line with CR LF. The export with secrets has a WireGuard key more. With
# ROUTER_SSH_NO_SECRETS set it has not: a user without the policy `sensitive`.
case $* in
  *"/export hide-sensitive") sed 's/$/\r/' "$routerExport" ;;
  *"/export show-sensitive")
    if [[ -n ${ROUTER_SSH_NO_SECRETS:-} ]]; then
      sed 's/$/\r/' "$routerExport"
    else
      sed -e 's/^add listen-port=13231 .*/& private-key="A-TEST-PRIVATE-KEY="/' -e 's/$/\r/' "$routerExport"
    fi
    ;;
  *) exit 1 ;;
esac
