{{flutter_js}}
{{flutter_build_config}}

// The loading screen from index.html. It fades out once the app runs.
const loading = document.querySelector('#loading');

_flutter.loader.load({
  onEntrypointLoaded: async function (engineInitializer) {
    loading.classList.add('main_done');
    const appRunner = await engineInitializer.initializeEngine();
    loading.classList.add('init_done');
    await appRunner.runApp();
    // Removes the loading screen after its fade-out transition.
    window.setTimeout(() => loading.remove(), 200);
    blockEdgeSwipeNavigation();
  },
});

// Stops touches that start at the left or right edge from triggering the browser's swipe
// navigation. See https://github.com/flutter/flutter/issues/55913#issuecomment-1248816491.
function blockEdgeSwipeNavigation() {
  const flutterView = document.querySelector('flutter-view');
  if (!flutterView) return;
  flutterView.addEventListener('touchstart', (e) => {
    if (e.pageX > 24 && e.pageX < window.innerWidth - 24) return;
    e.preventDefault();
  }, { passive: false });
}
