import unittest

from slopifc_authoring.audit import membership

try:
    import slopifc
except ModuleNotFoundError as exc:
    if exc.name != "slopifc":
        raise
    raise unittest.SkipTest("Install the ifc extra") from exc


class MembershipTests(unittest.TestCase):
    def test_missing_member_does_not_poison_siblings_or_change_strict_mode(self):
        data = b"""ISO-10303-21;
HEADER;
FILE_DESCRIPTION((''),'2;1');
FILE_NAME('','',(''),(''),'','','');
FILE_SCHEMA(('IFC4'));
ENDSEC;
DATA;
#1=IFCWALL('0000000000000000000001',$,'A',$,$,$,$,$,$);
#2=IFCWALL('0000000000000000000002',$,'B',$,$,$,$,$,$);
#10=IFCPROPERTYSINGLEVALUE('LoadBearing',$,IFCBOOLEAN(.T.),$);
#11=IFCPROPERTYSET('0000000000000000000011',$,'Pset_WallCommon',$,(#10));
#12=IFCRELDEFINESBYPROPERTIES('0000000000000000000012',$,$,$,(#1,#2,#3),#11);
ENDSEC;
END-ISO-10303-21;
"""
        with slopifc.open_bytes(data) as model:
            with self.assertRaisesRegex(RuntimeError, "#12: UnknownRef"):
                model.query_semantics([1, 2])
            self.assertEqual(
                membership(model),
                {
                    "memberships": [(12, 1, 11), (12, 2, 11)],
                    "skipped": [(12, "unresolved object", 3)],
                },
            )
            with self.assertRaisesRegex(RuntimeError, "#12: UnknownRef"):
                model.query_semantics([1, 2])
