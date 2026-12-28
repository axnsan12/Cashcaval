import 'dart:async';

/// A future that starts its work when somebody first waits for it.
///
/// The functions of the database that give both a stream and a future of the same rows return one of these, so that a
/// caller who only wants the stream doesn't pay for a second query.
class FutureOnDemand<T> implements Future<T> {
  FutureOnDemand(this._start);

  final Future<T> Function() _start;
  late final Future<T> _future = _start();

  @override
  Stream<T> asStream() => _future.asStream();

  @override
  Future<T> catchError(Function onError, {bool Function(Object error)? test}) =>
      _future.catchError(onError, test: test);

  @override
  Future<R> then<R>(FutureOr<R> Function(T value) onValue, {Function? onError}) =>
      _future.then(onValue, onError: onError);

  @override
  Future<T> timeout(Duration timeLimit, {FutureOr<T> Function()? onTimeout}) =>
      _future.timeout(timeLimit, onTimeout: onTimeout);

  @override
  Future<T> whenComplete(FutureOr<void> Function() action) => _future.whenComplete(action);
}
