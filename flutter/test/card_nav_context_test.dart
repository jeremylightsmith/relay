import 'package:flutter_test/flutter_test.dart';
import 'package:relay_mobile/features/card/card_nav_context.dart';

void main() {
  group('CardNavContext.seed', () {
    const items = [
      CardNavItem(ref: 'RLY-1', boardSlug: 'relay'),
      CardNavItem(ref: 'RLY-2', boardSlug: 'relay', kind: 'in_review'),
      CardNavItem(ref: 'RLY-3', boardSlug: 'relay'),
    ];

    test('seeks to the current ref and exposes prev/next', () {
      final ctx = CardNavContext.seed(items: items, currentRef: 'RLY-2');
      expect(ctx, isNotNull);
      expect(ctx!.index, 1);
      expect(ctx.prev?.ref, 'RLY-1');
      expect(ctx.next?.ref, 'RLY-3');
      expect(ctx.next?.boardSlug, 'relay');
    });

    test('at a boundary the missing neighbor is null (no wrap)', () {
      expect(
        CardNavContext.seed(items: items, currentRef: 'RLY-1')!.prev,
        isNull,
      );
      expect(
        CardNavContext.seed(items: items, currentRef: 'RLY-3')!.next,
        isNull,
      );
    });

    test('returns null when the list is empty or the ref is absent', () {
      expect(CardNavContext.seed(items: const [], currentRef: 'RLY-1'), isNull);
      expect(
        CardNavContext.seed(
          items: const [CardNavItem(ref: 'RLY-9', boardSlug: 'relay')],
          currentRef: 'RLY-1',
        ),
        isNull,
      );
    });

    test('at(ref) re-centers on a neighbor, keeping the same list', () {
      final ctx = CardNavContext.seed(
        items: items,
        currentRef: 'RLY-1',
      )!.at('RLY-2');
      expect(ctx, isNotNull);
      expect(ctx!.index, 1);
      expect(ctx.prev?.ref, 'RLY-1');
      expect(ctx.next?.ref, 'RLY-3');
    });
  });

  group('CardNavContext.afterDecision (RE532)', () {
    CardNavItem it(String ref, [String? kind]) =>
        CardNavItem(ref: ref, boardSlug: 'b', kind: kind);
    List<String> refs(CardNavContext ctx) => [for (final i in ctx.items) i.ref];

    test('skips a non-review row and recomputes prev/next on the shrunken '
        'list', () {
      final ctx = CardNavContext(
        items: [it('A', 'in_review'), it('B'), it('C', 'in_review')],
        index: 0,
      );

      final after = ctx.afterDecision('A', needsYouOrigin: false)!;

      expect(refs(after), ['B', 'C']);
      expect(after.current!.ref, 'C');
      expect(after.index, 1);
      expect(after.prev!.ref, 'B');
      expect(after.next, isNull);
    });

    test('wraps to the top after deciding the last qualifying card', () {
      final ctx = CardNavContext(
        items: [it('A', 'in_review'), it('B'), it('C', 'in_review')],
        index: 2,
      );

      final after = ctx.afterDecision('C', needsYouOrigin: false)!;

      expect(after.current!.ref, 'A');
      expect(refs(after), ['A', 'B']);
      expect(after.index, 0);
      expect(after.prev, isNull);
      expect(after.next!.ref, 'B');
    });

    test('returns null when nothing else needs review', () {
      final ctx = CardNavContext(
        items: [it('A', 'in_review'), it('B'), it('C', 'failed')],
        index: 0,
      );

      expect(ctx.afterDecision('A', needsYouOrigin: false), isNull);
    });

    test('the decided card itself never qualifies', () {
      final ctx = CardNavContext(items: [it('A', 'in_review')], index: 0);

      expect(ctx.afterDecision('A', needsYouOrigin: false), isNull);
    });

    test('needs_input qualifies only for a Needs-you origin', () {
      final ctx = CardNavContext(
        items: [
          it('A', 'in_review'),
          it('B', 'needs_input'),
          it('C', 'in_review'),
        ],
        index: 0,
      );

      expect(ctx.afterDecision('A', needsYouOrigin: false)!.current!.ref, 'C');
      expect(ctx.afterDecision('A', needsYouOrigin: true)!.current!.ref, 'B');
    });

    test('never mutates the input context', () {
      final ctx = CardNavContext(
        items: [it('A', 'in_review'), it('B'), it('C', 'in_review')],
        index: 0,
      );

      ctx.afterDecision('A', needsYouOrigin: false);

      expect(ctx.items, hasLength(3));
      expect(ctx.index, 0);
    });

    test('walkKinds is the one eligible-kinds definition', () {
      expect(CardNavContext.walkKinds(needsYouOrigin: false), {'in_review'});
      expect(CardNavContext.walkKinds(needsYouOrigin: true), {
        'in_review',
        'needs_input',
      });
      expect(CardNavContext.reviewWalkKinds, {'in_review'});
      expect(CardNavContext.needsYouWalkKinds, {'in_review', 'needs_input'});
    });

    test('current is items[index]', () {
      final ctx = CardNavContext(items: [it('A'), it('B')], index: 1);
      expect(ctx.current!.ref, 'B');
    });
  });
}
