#!/bin/zsh
# Self-test for notarize-app: an app that another build clears during the notary wait must come back before stapling.
root=${0:A:h:h}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
app="$work/Release/Test App.app"
mkdir -p "$app/Contents" "$work/bin"
# The fake notary clears the app, as a second build does, then accepts. The fake xcrun needs the app to exist.
print -r -- "#!/bin/zsh
rm -rf '$app'
echo '  status: Accepted'" > "$work/notary"
print -r -- '#!/bin/zsh
[[ -d ${@[-1]} ]] || { echo "stapler: ${@[-1]} does not exist"; exit 1; }' > "$work/bin/xcrun"
chmod +x "$work/notary" "$work/bin/xcrun"
if ! out=$(PATH="$work/bin:$PATH" make -s -C "$root" notarize-app INSTALL_APP="$app" NOTARY="$work/notary" NOTARY_KEY= NOTARY_ZIP="$work/app.zip" 2>&1); then
  echo "$out"
  echo "notarize-app must unzip the submitted app again when it is gone before stapling (see the Makefile)."
  exit 1
fi
