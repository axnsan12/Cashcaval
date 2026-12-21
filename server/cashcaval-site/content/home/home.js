// Shows the version, size and SHA-256 of the APK under the download button. The deploy writes
// /download/latest.json next to the APK. Without it the line stays hidden.
fetch("/download/latest.json", { cache: "no-cache" })
  .then((response) => (response.ok ? response.json() : null))
  .then((release) => {
    if (!release || !release.version || !release.sha256) return;
    const line = document.getElementById("release");
    const megabytes = Math.round(release.size / 1048576);
    line.append(`Version ${release.version} · ${megabytes} MB`, document.createElement("br"), "SHA-256 ");
    const hash = document.createElement("code");
    hash.textContent = release.sha256;
    line.append(hash);
    line.hidden = false;
  })
  .catch(() => {});
