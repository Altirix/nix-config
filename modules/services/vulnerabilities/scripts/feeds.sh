# Downloads the public vulnerability data for the monitoring VM, which has no way to the internet (../README.md).
# The new files replace the old ones only when all of them arrived.
# Env: NVD (URL, a file per year below it), KEV (URL), KERNEL (URL), EPSS (URL, a strftime pattern), YEARS, STATE_DIRECTORY
cd "$STATE_DIRECTORY" || exit
rm -rf new
mkdir new

get() {
  curl -sSfL --retry 5 --retry-delay 10 --max-time 900 -o "new/$2" "$1"
}

this_year=$(date +%Y)
files=()
for ((year = this_year - YEARS + 1; year <= this_year; year++)); do
  file=CVE-$year.json.xz
  if get "$NVD/$file" "$file"; then
    xz --test "new/$file"
    files+=("$file")
  elif [[ $year != "$this_year" || $(date +%m) != 01 ]]; then
    exit 1
  fi # else the first days of January, the new year has no file yet
done

get "$KEV" kev.json
jq -e '.vulnerabilities | length > 0' new/kev.json > /dev/null

get "$KERNEL" kernel.zip
unzip -tq new/kernel.zip

# A file a day, today's may not be out yet.
for ((days = 0; days <= 7; days++)); do
  if get "$(date -d "-$days day" +"$EPSS")" epss.csv.gz; then
    break
  fi
done
gzip --test new/epss.csv.gz

jq -n '{fetched: (now | floor), nvd: $ARGS.positional}' --args "${files[@]}" > new/index.json
chmod -R a+rX new
rm -rf current
mv new current
