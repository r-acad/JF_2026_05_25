#!/usr/bin/env python3
"""Build original NAFEMS figures, case cards and report from recorded JFEM results.

python validation/NAFEMS/build_nafems_report.py --output-dir build/nafems_report
Dependencies: numpy, matplotlib, reportlab, pypdf. No external documents needed.
"""
from pathlib import Path
from datetime import datetime, timezone
import argparse
import hashlib
import json
import math

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
from matplotlib.collections import PolyCollection, LineCollection
from matplotlib.colors import LinearSegmentedColormap, Normalize
from matplotlib.cm import ScalarMappable
import numpy as np
from pypdf import PdfReader, PdfWriter
from reportlab.pdfgen import canvas
from reportlab.lib.colors import HexColor
from reportlab.lib.pagesizes import A4
from reportlab.pdfbase import pdfmetrics
from reportlab.pdfbase.ttfonts import TTFont
from reportlab.lib.utils import simpleSplit

NAVY,TEAL,INK,GREY,PALE,LINE,AMBER = "#122e46","#006e69","#19354a","#486071","#edf4f6","#cddde3","#a34413"
W,H=A4
L,R=38,W-38
for name,suffix in (("Body",""),("Bold","-Bold")):
    font=Path(matplotlib.get_data_path())/"fonts"/"ttf"/("DejaVuSans"+suffix+".ttf")
    pdfmetrics.registerFont(TTFont(name,str(font)))
plt.rcParams.update({"font.family":"DejaVu Sans","font.size":9,"text.color":INK,
                     "axes.labelcolor":GREY,"xtick.color":GREY,"ytick.color":GREY})


def read(path):
    return json.loads(path.read_text(encoding="utf-8"))


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def export(fig,folder,name):
    for suffix in ("svg","png"):
        fig.savefig(folder/f"{name}.{suffix}",dpi=190,facecolor="#ffffff",metadata={"Creator":"JFEM"})
    plt.close(fig)


def skin(elements):
    exterior={}
    for e in elements:
        nodes=e["nodes"]
        if len(nodes)==8:
            sides=[(0,1,2,3),(4,5,6,7),(0,1,5,4),(1,2,6,5),(2,3,7,6),(3,0,4,7)]
        else:
            sides=[range(len(nodes))]
        for side in sides:
            ids=[nodes[i]-1 for i in side]
            key=tuple(sorted(ids))
            if key in exterior:
                del exterior[key]
            else:
                exterior[key]=ids
    return list(exterior.values())


def figure(meta,data,folder):
    le=meta["benchmark"]
    xyz=np.array([[p["x"],p["y"],p["z"]] for p in data["nodes"]])
    assert [p["id"] for p in data["nodes"]]==list(range(1,len(xyz)+1))
    u=np.linalg.norm(np.asarray(data["states"][0]["displacements"]),axis=1)*1000
    assert len(u)==len(xyz) and np.isfinite(u).all()
    fig=plt.figure(figsize=(8,3.8))
    ax=fig.add_axes([.023,.07,.735,.87])
    cm=LinearSegmentedColormap.from_list("ocean",["#173c69","#347aa4","#38aaa2","#a4d79a","#ffd372","#df643a"])
    norm=Normalize(0,float(u.max()))
    pt=meta["target_point_m"]
    if le in ("LE7","LE8"):
        # The central meridian is represented by actual nodes in the revolved sector.
        mask=np.abs(xyz[:,1])<1e-10
        xz=xyz[mask][:,[0,2]]
        values=u[mask]
        ax.add_collection(LineCollection(np.stack((xz[:-1],xz[1:]),axis=1),
            colors=cm(norm((values[1:]+values[:-1])/2)),linewidths=5))
        ax.plot([0,0],[0,xz[:,1].max()],color=LINE,ls="--",lw=1)
        ax.plot([0,xz[0,0]],[0,0],color=LINE,ls="--",lw=1)
        ax.text(0,0,"Axis",va="top",ha="center",color=GREY)
        p=np.array([pt[0],pt[2]])
        fig.text(.10,.51,"Meridian section",fontsize=9,color=GREY,rotation=90,ha="center",va="center")
    else:
        eye=np.array({"LE2":[2,1,1.1],"LE3":[1.4,1,1.05],"LE5":[.4,-1,.45],
                      "LE10":[.35,-1,1.1],"LE11":[1,.7,-1]}.get(le,[0,0,1.]),float)
        eye/=np.linalg.norm(eye)
        up=[0,1,0] if le in ("LE1","LE6","LE11") else [0,0,1]
        x=np.cross(up,eye)
        x/=np.linalg.norm(x)
        proj=np.array([x,np.cross(eye,x)]).T
        xy=xyz@proj
        faces=sorted(skin(data["elements"]),key=lambda f:xyz[f].mean(axis=0)@eye)
        ax.add_collection(PolyCollection([xy[f] for f in faces],
            facecolors=cm(norm([u[f].mean() for f in faces])),edgecolors=(.04,.17,.22,.46),
            linewidths=.18 if len(faces)>1000 else .31))
        p=np.asarray(pt)@proj if pt is not None else None
    if p is not None:
        ax.scatter(*p,s=49,edgecolor="#ffffff",lw=1.5,color=NAVY,zorder=6)
        ax.annotate("Probe",xy=p,xytext=(-8,14),textcoords="offset points",ha="right",
                    bbox=dict(boxstyle="round,pad=.35",fc=NAVY,ec="none"),color="#ffffff",fontsize=8)
    ax.autoscale_view()
    ax.set_aspect("equal")
    ax.margins(.12)
    ax.axis("off")
    cb=fig.colorbar(ScalarMappable(norm=norm,cmap=cm),cax=fig.add_axes([.80,.21,.023,.55]),
                    ticks=np.linspace(0,u.max(),5),format="%.4g")
    cb.outline.set_visible(False)
    cb.ax.tick_params(length=0,pad=7)
    fig.text(.79,.81,"|u|   mm",fontsize=10,color=NAVY,weight="bold")
    fig.text(.79,.09,"Original geometry",fontsize=8,color=GREY)
    export(fig,folder,"deformation")


def trend(meta,folder):
    rows=meta["convergence"]
    fig,ax=plt.subplots(figsize=(8,2.52))
    fig.subplots_adjust(left=.095,right=.96,bottom=.22,top=.79)
    ax.axhspan(-5,5,color="#eef7f5")
    ax.axhline(0,lw=1,color=GREY)
    for y in (-5,5):
        ax.axhline(y,lw=.8,ls="--",color=AMBER)
    for prefix,name,c in (("","Primary model",TEAL),("solid_","Solid sector",AMBER)):
        series={r["run"]:r["signed_error_percent"] for r in rows}
        if prefix+"fine" in series:
            ax.plot(range(3),[series[prefix+s] for s in ("coarse","medium","fine")],
                    marker="o",ms=6,lw=2,color=c,label=name)
    ax.set_xlim(-.12,2.12)
    ax.set_xticks(range(3),["Coarse","Medium","Fine"])
    ax.set_ylim(-7,7)
    ax.set_yticks([-5,0,5],["-5%","0%","+5%"])
    ax.spines[:].set_visible(False)
    ax.tick_params(length=0,pad=7)
    ax.legend(loc="lower left",bbox_to_anchor=(0,1),ncol=2,frameon=False,borderaxespad=0)
    ax.text(1,1.08,"Shading = project band",transform=ax.transAxes,ha="right",color=GREY)
    export(fig,folder,"response")


class Sheet:
    def __init__(self,file,title):
        self.c=canvas.Canvas(str(file),pagesize=A4,pageCompression=1)
        self.c.setTitle(title)
        self.c.setAuthor("JFEM validation")
        self.c.setCreator("JFEM validation report builder")

    def txt(self,x,y,s,size=10,color=INK,bold=False,right=False):
        font="Bold" if bold else "Body"
        c=self.c
        c.setFont(font,size)
        c.setFillColor(HexColor(color))
        if right:
            c.drawRightString(x,H-y,str(s))
        else:
            c.drawString(x,H-y,str(s))

    def rect(self,x,y,w,h,color):
        self.c.setFillColor(HexColor(color))
        self.c.rect(x,H-y-h,w,h,fill=1,stroke=0)

    def para(self,y,s,x=L,width=R-L,size=9.4,color=INK):
        for line in simpleSplit(s,"Body",size,width):
            self.txt(x,y,line,size,color)
            y+=size*1.41
        return y

    def head(self,tag,title,sub,folio):
        self.rect(0,0,W,7,TEAL)
        self.txt(L,37,"JFEM    /    LINEAR ELASTIC VALIDATION",9,TEAL,True)
        self.txt(R,37,tag,9,TEAL,True,True)
        self.txt(L,77,title,23,NAVY,True)
        self.txt(L,100,sub,10,GREY)
        self.rect(L,797,R-L,1,LINE)
        self.txt(L,815,"SOL 101     /     14 DEC 2026     /     INDEPENDENT JFEM MODELS",7.7,GREY,True)
        self.txt(R,815,folio,8,GREY,True,True)

    def block(self,y,topic,text):
        self.txt(L,y,topic,10,TEAL,True)
        return self.para(y,text,L+105,R-L-105)+9

    def img(self,path,y,h):
        self.c.drawImage(str(path),L,H-y-h,R-L,h,preserveAspectRatio=True,anchor="c")

    def row(self,y,values,positions,header=False,alt=False,size=9,bad=False):
        if header or alt:
            self.rect(L,y-14,R-L,21,NAVY if header else PALE)
        for i,(val,x) in enumerate(zip(values,positions)):
            color="#ffffff" if header else AMBER if bad and i==len(values)-1 else INK
            self.txt(abs(x),y,val,size,color,header or i==0,x<0)

    def done(self):
        self.c.showPage()


def show(r,key):
    return f"{r[key]*(1000 if r['unit']=='m' else 1):.6g}"


def gap(r):
    e=r["signed_error_percent"]
    return f"{e:+.3f}%" if abs(e)>.0005 else "<0.001%"


def card(meta,out):
    le=meta["benchmark"]
    rows=meta["convergence"]
    r=rows[0]
    unit="mm" if r["unit"]=="m" else r["unit"]
    sheet=Sheet(out/"case_card.pdf",f"JFEM | NAFEMS {le} | "+meta["title"])
    s=sheet
    s.head(f"NAFEMS   /   {le}",meta["title"],meta["description"]+"   ·   "+r["element"]+"   ·   Fine mesh","01   /   02")
    for j,(label,val) in enumerate([("JFEM",show(r,"value")+" "+unit),("REFERENCE",show(r,"reference")+" "+unit),("SIGNED GAP",gap(r))]):
        x=L+175*j
        s.rect(x,121,168,59,PALE)
        s.txt(x+11,139,label,8,GREY,True)
        s.txt(x+11,165,val,15,NAVY,True)
    s.img(out/"figures/deformation.png",188,228)
    s.txt(L,434,f"{r['elements']:,} elements   /   {r['nodes']:,} nodes     ·     Displacement magnitude on the undeformed model",9,GREY)
    s.rect(L,451,R-L,1,LINE)
    y=477
    for label,key in [("Geometry","geometry"),("Material","material"),("Constraints","boundary_conditions"),("Loading","loading"),("Measurement","extraction")]:
        y=s.block(y,label,meta[key])
    assert y<758,(le,y)
    s.txt(L,766,"Data files",9,TEAL,True)
    s.txt(L+105,766,"model.bdf    /    observation.json    /    results/static.jfem",9,INK)
    s.done()
    s.head(f"NAFEMS   /   {le}","Mesh refinement","Signed difference as a percentage of the absolute published target","02   /   02")
    s.img(out/"figures/response.png",119,161)
    cols=[46,-238,-325,-420,-493,-548]
    s.row(311,["Model / level","Elements","Nodes","JFEM ("+unit+")","Gap","Check"],cols,True,size=8.7)
    y=335
    bylevel={q["run"]:q for q in rows}
    for i,level in enumerate(("coarse","medium","fine","solid_coarse","solid_medium","solid_fine")):
        if level not in bylevel:
            continue
        q=bylevel[level]
        s.row(y,[level.replace("_"," ").title(),f"{q['elements']:,}",f"{q['nodes']:,}",show(q,"value"),gap(q),q["status"]],
              cols,alt=i%2==0,size=8.8,bad=q["status"]=="FAIL")
        y+=22
    y=s.block(y+18,"Interpretation",meta["limits"][0])
    y=s.block(y,"Decision rule","Absolute relative difference at most 5%. This project screen is separate from mesh convergence and from product certification.")
    y=s.block(y,"Traceability","Each deck has its own observation.json. See results/comparison.csv for detailed comparisons and results/run_receipts.json for the solver and input hashes.")
    assert y<711,(le,y)
    s.rect(L,714,R-L,1,LINE)
    s.txt(L,735,"PUBLISHED REFERENCE",8,TEAL,True)
    s.para(753,f"ESRD, Inc. (2018), Benchmarks Guide, The Standard NAFEMS Benchmarks: Linear Elastic Tests, p. {meta['reference_page']}, {le}. NAFEMS reference block, citing TNSB, Rev. 3 (1990). View the cited page.",size=8.9)
    s.c.linkURL(meta["references"][0]["url"],(L,H-781,R,H-739),relative=0)
    s.done()
    s.c.save()


def build(path,root):
    meta=read(path)
    folder=path.parent
    out=root/meta["id"]
    plots=out/"figures"
    plots.mkdir(parents=True,exist_ok=True)
    datafile=folder/meta["visual_file"]
    figure(meta,read(datafile),plots)
    trend(meta,plots)
    card(meta,out)
    (out/"metrics.csv").write_bytes((folder/"metrics.csv").read_bytes())
    files=[*plots.glob("*.svg"),*plots.glob("*.png"),out/"case_card.pdf",out/"metrics.csv"]
    rec=dict(schema="jfem.validation.case_card.v1",case_id=meta["id"],built_utc=datetime.now(timezone.utc).isoformat(),
             pdf_pages=2,case_metadata_sha256=digest(path),visual_data_sha256=digest(datafile),
             builder_sha256=digest(Path(__file__)),source="Recorded JFEM displacement fields and signed benchmark comparisons",
             artifacts={p.relative_to(out).as_posix():digest(p) for p in files})
    (out/"case_card_receipt.json").write_text(json.dumps(rec,indent=2)+"\n",encoding="utf-8")
    return dict(id=meta["id"],pages=2,output=str(out),figures=2)


def overview(cases,root):
    tmp=root/"overview.pdf"
    s=Sheet(tmp,"JFEM | NAFEMS linear elastic tests")
    s.head("VALIDATION REPORT   /   01","Nine linear elastic benchmarks",
           "An independent JFEM implementation of the nine tests covered by the 2018 ESRD guide","01   /   02")
    series=[r for m in cases for r in m["convergence"]]
    fines=[m["convergence"][0] for m in cases]
    misses=[r for r in series if r["status"]=="FAIL"]
    passed=sum(r["status"]=="PASS" for r in fines)
    s.rect(L,121,R-L,101,NAVY)
    for j,(value,caption) in enumerate([(f"{passed} / 9","Primary checks within 5%"),
                 (str(len(series)),"Static analyses completed"),(str(len(misses)),"Outside the 5% band")]):
        x=L+14+j*170
        s.txt(x,173,value,28,"#ffffff",True)
        s.txt(x,199,caption,9,"#d4ebed")
    s.txt(L,255,"Fine mesh results",15,NAVY,True)
    s.txt(R,255,"Stress in MPa   /   LE3 displacement in mm",8.5,GREY,right=True)
    pos=[46,88,-334,-419,-481]
    s.row(285,["Test","Model","Target","JFEM","Gap"],pos,True)
    for i,(m,r) in enumerate(zip(cases,fines)):
        y=310+27*i
        if i%2==0:
            s.rect(L,y-16,R-L,25,PALE)
        s.row(y,[m["benchmark"],m["title"],show(r,"reference"),show(r,"value"),gap(r)],pos,size=8.8)
        x=521
        bar=5.9*r["signed_error_percent"]
        s.rect(x-0.4,y-12,.8,17,"#9eb4bf")
        s.rect(min(x,x+bar),y-7,max(.75,abs(bar)),6,TEAL if bar>=0 else NAVY)
    s.rect(L,550,R-L,1,LINE)
    s.para(571,"Gap = (JFEM - target) / |target|. Bars extend left for lower signed values and right for higher values. All tests use the published NAFEMS reference block in the guide.",size=9,color=GREY)
    y=s.block(636,"Largest gap","LE8 gives 91.17 MPa against 94.55 MPa in the thin-shell model. A separate solid sector gives 89.72 MPa, outside the project band. Both comparisons are retained.")
    y=s.block(y,"Decision","Four of nine primary results are within 1%. All nine are within 5%. The 5% band is a JFEM reporting choice, independent of NAFEMS approval. The next page shows the four results outside it.")
    s.txt(L,774,"Read pages 3-20 for the mesh, boundary conditions, observation and limitations of each test.",9,TEAL,True)
    s.done()
    s.head("VALIDATION REPORT   /   02","What changes with refinement",
           "Signed gaps at each mesh level   ·   Brown values exceed the 5% project band","02   /   02")
    pos=[46,-245,-348,-446,-546]
    s.row(140,["Test / formulation","Coarse","Medium","Fine","Fine elements"],pos,True)
    y=164
    for m in cases:
        for alt in (False,True):
            rows={r["run"].replace("solid_",""):r for r in m["convergence"] if r["run"].startswith("solid_")==alt}
            if not rows:
                continue
            fam="solid sector" if alt else "shell sector" if m["benchmark"] in ("LE7","LE8") else rows["fine"]["element"]
            s.txt(46,y,m["benchmark"]+"   /   "+fam,9,NAVY,True)
            for x,lev in zip(pos[1:],("coarse","medium","fine")):
                r=rows[lev]
                s.txt(-x,y,gap(r),9,AMBER if r["status"]=="FAIL" else INK,r["status"]=="FAIL",True)
            s.txt(546,y,f"{rows['fine']['elements']:,}",9,INK,right=True)
            s.rect(L,y+7,R-L,.55,LINE)
            y+=23
    y=s.block(y+14,"Shell or solid","The ESRD guide attributes LE7 and LE8 to shell theory. The primary models use shell midsurfaces. Supplementary solids resolve the actual thickness and pressure radius. The two formulations need not converge to the same value.")
    y=s.block(y,"Recovery","Stresses use fixed centroid stencils in observation.json, with signed fibre selection and extrapolation where required. LE3 reads the loaded grid directly. The reference values come from the guide’s NAFEMS reference blocks.")
    y=s.block(y,"Open issues","Check the pressure radius and precise probe location at the LE8 curvature transition. LE6 is non-monotone. LE10 and LE11 need more resolution for precise edge stresses. Refinement alone cannot resolve a difference in model assumptions.")
    y=s.block(y,"Reproduction","Use the public manifest with --family nafems --include-supplemental. The native results, model checksums and signed comparisons are archived with each case. The meshes, figures and numerical results were produced independently.")
    assert y<752,y
    s.para(759,"ESRD, Inc. (2018), Benchmarks Guide, The Standard NAFEMS Benchmarks: Linear Elastic Tests. Numerical targets are attributed to TNSB, Rev. 3 (1990) through the guide.",size=8.6,color=GREY)
    s.done()
    s.c.save()
    doc=PdfWriter()
    doc.append(str(tmp),outline_item="Results and method")
    for m in cases:
        doc.append(str(root/m["id"]/"case_card.pdf"),outline_item=m["benchmark"]+"  "+m["title"])
    doc.add_metadata({"/Title":"JFEM | NAFEMS linear elastic validation","/Author":"JFEM validation"})
    doc.write(str(root/"NAFEMS_REPORT.pdf"))
    assert len(PdfReader(root/"NAFEMS_REPORT.pdf").pages)==2+2*len(cases)


if __name__=="__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cases-root",type=Path,default=Path(__file__).parent/"cases")
    parser.add_argument("--output-dir",type=Path,required=True)
    args=parser.parse_args()
    paths=sorted(args.cases_root.glob("NAFEMS_LE*/case.json"))
    if len(paths)!=9:
        parser.error("Expected nine NAFEMS LE case cards")
    for path in paths:
        build(path,args.output_dir)
    overview([read(p) for p in paths],args.output_dir)
