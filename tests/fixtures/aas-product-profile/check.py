"""Independent standards-validation oracle for a synthetic AAS example; no deployable."""
import copy,json,sys
from pathlib import Path
from jsonschema import Draft201909Validator, ValidationError
schema = json.loads(Path(sys.argv[1]).read_text())
out = Path(sys.argv[2])
validator = Draft201909Validator(schema)
validator.check_schema(schema)
sid="urn:example:submodel:widget"
def ref(s): return {"type":"ModelReference","keys":[{"type":"Submodel","value":s}]}
def shell(ident,asset,kind):
    return {"id":ident,"idShort":"Widget","modelType":"AssetAdministrationShell",
            "assetInformation":{"assetKind":kind,"globalAssetId":asset},"submodels":[ref(sid)]}
def profile(rev):
    return {"assetAdministrationShells":[shell("urn:example:shell:widget","urn:example:asset:widget","Type"),
        shell("urn:example:shell:serial-one","urn:example:asset:serial-one","Instance")],
        "submodels":[{"id":sid,"idShort":"Configuration","modelType":"Submodel",
            "submodelElements":[{"idShort":"Revision","modelType":"Property","valueType":"xs:string","value":rev}]}]}
def check_links(doc):
    targets={s["id"] for s in doc["submodels"]}
    for a in doc["assetAdministrationShells"]:
        for r in a.get("submodels",[]):
            assert r["keys"][0]["value"] in targets, "dangling model reference"
for rev in ("R1","R2"):
    d=profile(rev); validator.validate(d); check_links(d); (out/(rev+".json")).write_text(json.dumps(d,ensure_ascii=False,sort_keys=True,indent=2)+"\n")
r1=profile("R1");r2=profile("R2")
assert [x["assetInformation"]["globalAssetId"] for x in r1["assetAdministrationShells"]]==[x["assetInformation"]["globalAssetId"] for x in r2["assetAdministrationShells"]]
assert r1["submodels"]!=r2["submodels"]
print("PASS AAS v3.2 schema, stable asset type and serial IDs across revisions, separate model reference")
for name,change in [("missing assetInformation",lambda d:d["assetAdministrationShells"][0].pop("assetInformation")),("invalid kind",lambda d:d["assetAdministrationShells"][0]["assetInformation"].update(assetKind="UNKNOWN")),("invalid modelType",lambda d:d["submodels"][0].update(modelType="UNKNOWN"))]:
    d=copy.deepcopy(r1);change(d)
    try: validator.validate(d)
    except ValidationError: print("PASS rejected",name)
    else: raise AssertionError(name)
dangling=copy.deepcopy(r1);dangling["assetAdministrationShells"][0]["submodels"][0]["keys"][0]["value"]="urn:example:missing"
validator.validate(dangling)
try:check_links(dangling)
except AssertionError:print("PASS schema-valid dangling reference rejected by semantic link oracle")
else:raise AssertionError("dangling")
