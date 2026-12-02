import unittest
from owned_fullscreen_site import FixtureState


def report(document_id, client_sequence, **change):
    return dict({'document': document_id, 'sequence': client_sequence, 'reason': 'input',
                 'draft': 'Native dirty draft', 'dirty': True, 'fullscreen': False,
                 'focused': 'draft', 'trusted': False, 'activation': False,
                 'width': 700, 'height': 500, 'error': ''}, **change)


class FullscreenFixtureChecks(unittest.TestCase):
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
