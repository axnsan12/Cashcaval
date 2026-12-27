import 'dart:async';

/// How long a round waits for the values that are missing. A slow phone runs the queries of one write within it.
const Duration newestOfEachWait = Duration(milliseconds: 250);

/// Combines the newest value of each of [streams] into one list, for a total that several queries add up to.
///
/// A write makes each stream give a new value, one after the other. The combined stream gives them together, once the
/// last one is in, so that a page redraws once. When some of them don't come within [newestOfEachWait], it goes on with
/// the values it has. `StreamZip` pairs the values by their count instead: a stream that gives one value more or less
/// than the others, because it was paused or two writes came close together, leaves its total one write behind.
///
/// A pause reaches all of [streams], so that their queries rest too.
Stream<List<T>> newestOfEach<T>(Iterable<Stream<T>> streams) {
  List<Stream<T>> sources = streams.toList();
  if (sources.isEmpty) return const Stream.empty();
  late StreamController<List<T>> controller;
  List<StreamSubscription<T>> subscriptions = [];
  Map<int, T> newest = {};
  // The streams that gave a value since the last list.
  Set<int> fresh = {};
  int open = sources.length;
  Timer? wait;

  void give() {
    wait?.cancel();
    if (fresh.isEmpty || newest.length < sources.length) return;
    fresh.clear();
    controller.add([for (int i = 0; i < sources.length; i++) newest[i] as T]);
  }

  void giveWhenComplete() {
    wait?.cancel();
    if (fresh.length == sources.length) {
      give();
    } else if (fresh.isNotEmpty && newest.length == sources.length) {
      wait = Timer(newestOfEachWait, give);
    }
  }

  controller = StreamController<List<T>>(
    onListen: () {
      for (int i = 0; i < sources.length; i++) {
        subscriptions.add(sources[i].listen(
          (value) {
            newest[i] = value;
            fresh.add(i);
            giveWhenComplete();
          },
          onError: controller.addError,
          onDone: () {
            if (--open > 0) return;
            give();
            controller.close();
          },
        ));
      }
    },
    onPause: () {
      wait?.cancel();
      for (StreamSubscription<T> subscription in subscriptions) {
        subscription.pause();
      }
    },
    onResume: () {
      for (StreamSubscription<T> subscription in subscriptions) {
        subscription.resume();
      }
      giveWhenComplete();
    },
    onCancel: () async {
      wait?.cancel();
      await Future.wait([for (StreamSubscription<T> subscription in subscriptions) subscription.cancel()]);
    },
  );
  return controller.stream;
}
