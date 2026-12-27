// Shows the version, size and SHA-256 of the release under the download button, and points the
// button at that release's APK on GitHub, whose file name carries the version. The deploy writes
// /download/latest.json. Without it the line stays hidden and the button keeps its link to the page
// of the latest release. The page holds a placeholder of the same size, so nothing moves when the line comes.
fetch("/download/latest.json", { cache: "no-cache" })
  .then((response) => (response.ok ? response.json() : null))
  .then((release) => {
    if (!release || !release.version || !release.sha256) return;
    if (release.url) document.getElementById("download").href = release.url;
    const line = document.getElementById("release");
    const megabytes = Math.round(release.size / 1048576);
    line.replaceChildren(`Version ${release.version} · ${megabytes} MB`);
    if (release.page) {
      const notes = document.createElement("a");
      notes.href = release.page;
      notes.textContent = "release notes";
      line.append(" · ", notes);
    }
    line.append(document.createElement("br"), "SHA-256 ");
    const hash = document.createElement("code");
    hash.textContent = release.sha256;
    line.append(hash);
    line.classList.remove("loading");
  })
  .catch(() => {});
