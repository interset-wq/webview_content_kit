const labels = window.APP_LABELS;

fetch('../api/hello?name=webview')
  .then((response) => response.json())
  .then((data) => {
    document.getElementById('status').textContent =
      `${data.message} (${labels.retry})`;
  })
  .catch((error) => {
    document.getElementById('status').textContent = String(error);
  });
