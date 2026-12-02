import unittest
from owned_fullscreen_site import FixtureState


def report(document_id, client_sequence, **change):
    return dict({'document': document_id, 'sequence': client_sequence, 'reason': 'input',
                 'draft': 'Native dirty draft', 'dirty': True, 'fullscreen': False,
                 'focused': 'draft', 'trusted': False, 'activation': False,
                 'width': 700, 'height': 500, 'error': ''}, **change)


class FullscreenFixtureChecks(unittest.TestCase):
    def test_retains_an_escape_report_without_assuming_it_exits_fullscreen(self):
        state = FixtureState(); document = state.new_document()
        diagnostic = self.diagnostic(lastKey='Escape', lastKeyTrusted=True)
        for sequence, reason in enumerate(['escape-key', 'escape-key-up'], 1):
            try:
                accepted = state.accept(report(document, sequence, reason=reason, fullscreen=True, diagnostic=diagnostic))
            except ValueError:
                self.fail('A bounded Escape report must be retained even when fullscreen remains active')
            self.assertIs(accepted, True)
        self.assertTrue(state.snapshot()['latest']['fullscreen'])
        self.assertEqual(state.snapshot()['latest']['diagnostic']['lastKey'], 'Escape')

    def test_retains_bounded_css_screen_and_visual_viewport_calibration(self):
        state = FixtureState(); document = state.new_document()
        diagnostic = self.diagnostic(screenWidth=1024, screenHeight=768, viewportScale=1.0)
        try:
            accepted = state.accept(report(document, 1, diagnostic=diagnostic))
        except ValueError:
            self.fail('Valid CSS screen and visual viewport calibration must be retained')
        self.assertTrue(accepted)
        for change in [dict(screenWidth=True), dict(screenHeight=9000), dict(viewportScale=float('nan')),
                       dict(viewportScale=float('inf')), dict(viewportScale=True), dict(viewportScale=0)]:
            with self.subTest(change=change), self.assertRaises(ValueError):
                state.accept(report(document, 2, diagnostic=dict(diagnostic, **change)))

    def diagnostic(self, **change):
        return dict({'fullscreenEnabled': True, 'documentHasFocus': True, 'visibility': 'visible',
                     'readyState': 'complete', 'targetConnected': True, 'targetOwnDocument': True,
                     'targetNode': 'MAIN', 'requestType': 'function', 'errorName': 'InvalidStateError',
                     'errorMessage': 'The object is in an invalid state.', 'fullscreenErrors': 1,
                     'lastKey': ' ', 'lastKeyTrusted': True, 'mediaPresent': False,
                     'mediaReadyState': 0, 'mediaWidth': 0, 'mediaHeight': 0,
                     'activationNow': False}, **change)

    def test_retains_effective_fullscreen_eligibility_and_structured_rejection(self):
        state = FixtureState(); document = state.new_document()
        diagnostic = self.diagnostic()
        try:
            accepted = state.accept(report(document, 1, reason='fullscreenerror', diagnostic=diagnostic))
        except ValueError:
            self.fail('Valid owned fullscreen eligibility and structured rejection were rejected')
        self.assertIs(accepted, True)
        self.assertEqual(state.snapshot()['latest']['diagnostic'], diagnostic)

    def test_rejects_invalid_or_unbounded_diagnostic_state(self):
        state = FixtureState(); document = state.new_document()
        for change in [{'fullscreenEnabled': 1}, {'mediaReadyState': 5}, {'mediaWidth': -1},
                       {'errorMessage': 'x'*513}, {'visibility': 'unknown'}, {'readyState': 'unknown'},
                       {'lastKeyTrusted': 'true'}, {'fullscreenErrors': -1}, {'extra': True}]:
            with self.subTest(change=change), self.assertRaises(ValueError):
                state.accept(report(document, 1, diagnostic=self.diagnostic(**change)))

    def test_assigns_a_new_document_identity_to_each_page_response(self):
        state = FixtureState(); first = state.new_document()
        self.assertIsInstance(first, str)
        self.assertNotEqual(first, state.new_document())

    def test_keeps_the_newest_client_state_when_posts_arrive_out_of_order(self):
        state = FixtureState(); document = state.new_document()
        self.assertIs(state.accept(report(document, 2, fullscreen=True)), True)
        self.assertIs(state.accept(report(document, 1)), False)
        self.assertEqual(state.snapshot()['latest']['sequence'], 2)
        self.assertIs(state.snapshot()['latest']['fullscreen'], True)

    def test_a_reload_cannot_masquerade_as_the_original_document(self):
        state = FixtureState(); first = state.new_document()
        self.assertIs(state.accept(report(first, 20)), True)
        second = state.new_document()
        self.assertIs(state.accept(report(second, 1, draft='Initial', dirty=False)), True)
        self.assertEqual(state.snapshot()['documents'], [first, second])
        self.assertEqual(state.snapshot()['latest']['document'], second)

    def test_rejects_unissued_documents_and_invalid_report_values(self):
        state = FixtureState(); document = state.new_document()
        for change in [{'document': 'unissued'}, {'sequence': True}, {'sequence': 0},
                       {'draft': 'x' * 513}, {'fullscreen': 'true'}, {'trusted': 1},
                       {'width': -1}, {'height': 9000}, {'reason': 'unrelated'}, {'extra': 1}]:
            with self.subTest(change=change), self.assertRaises(ValueError):
                state.accept(report(document, 1, **change))


if __name__ == '__main__':
    unittest.main()
