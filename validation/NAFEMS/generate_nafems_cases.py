#!/usr/bin/env python3
"""Generate independent SI decks for the nine NAFEMS tests in the 2018 ESRD guide.

Python 3 + NumPy. Run into a fresh directory, e.g.
python validation/NAFEMS/generate_nafems_cases.py --output-dir build/nafems
The JSON beside each BDF describes the observation stencil used by the suite.
No source figures, third-party meshes or external results are used.
"""
from pathlib import Path
import argparse
import json
from math import cos, sin, pi, tan, sqrt, asin, radians
import numpy as np

PAGES = {1:4, 2:8, 3:12, 5:15, 6:19, 7:23, 8:26, 10:29, 11:32}
GUIDE = "ESRD, Benchmarks Guide, The Standard NAFEMS Benchmarks: Linear Elastic Tests (2018)"
SOURCE = ("https://www.esrd.com/wp-content/uploads/dlm_uploads/"
          "Benchmarks-Guide-Standard-NAFEMS-Benchmarks-Linear-Elastic-Tests.pdf")
# n is a mesh parameter, not element order. All geometries use first-order elements.
LEVELS = {1:[8,16,32], 2:[4,8,16], 3:[4,8,16], 5:[4,8,16],
          6:[8,16,32], 7:[2,4,8], 8:[2,4,8], 10:[4,6,8], 11:[3,5,8]}


def fmt(v):
    return "0." if abs(v)<1.e-14 else f"{v:.14g}"


def xyz(v):
    return ",".join(map(fmt,v))


class Model:
    def __init__(self, number, n, title, thickness=None, E=210.e9):
        self.le,self.n,self.title,self.t,self.E=number,n,title,thickness,E
        self.nodes={}
        self.cds={}
        self.conn={}
        self.fixed={}
        self.forces={}
        self.moments={}
        self.systems=[]
        self.temp={}

    def node(self, pt, lock="", cd=0):
        i=len(self.nodes)+1
        self.nodes[i]=np.array(pt,dtype=float)
        self.fixed[i]=set(lock)
        self.cds[i]=cd
        return i

    def element(self, *conn):
        eid=len(self.conn)+1
        assert len(set(conn))==len(conn)
        self.conn[eid]=conn
        return eid

    def force(self, i, v, moment=False):
        target=self.moments if moment else self.forces
        target[i]=target.get(i,np.zeros(3))+np.asarray(v)

    def pressure(self, face, pressure):
        # Integrate the directed area vector with bilinear shape functions.
        coords=np.array([self.nodes[i] for i in face])
        if len(face)==3:
            a,b,c=coords
            forces=np.tile(pressure*np.cross(b-a,c-a)/6,(3,1))
        else:
            a,b=np.array([[-1,-1],[1,-1],[1,1],[-1,1]]).T
            forces=np.zeros((4,3))
            for u in (-1/sqrt(3),1/sqrt(3)):
                for v in (-1/sqrt(3),1/sqrt(3)):
                    N=(1+a*u)*(1+b*v)/4
                    du=(a*(1+b*v)/4)@coords
                    dv=(b*(1+a*u)/4)@coords
                    forces+=np.outer(N,pressure*np.cross(du,dv))
        for i,v in zip(face,forces):
            self.force(i,v)

    def observe(self, point, field, location, samples):
        ids,weights=zip(*samples)
        assert abs(sum(weights)-1)<1e-10
        self.point=point
        self.selector=dict(element_type="chexa" if self.t is None else "quad4",
                           field=field,location=location,element_ids=ids,weights=weights)

    def write(self, folder):
        folder.mkdir(parents=True,exist_ok=True)
        le=self.le
        lines=[f"$ JFEM project-authored benchmark model | NAFEMS LE{le} | mesh parameter {self.n}",
               "$ "+GUIDE+f", p. {PAGES[le]}.",
               "$ Numerical specification attributed to NAFEMS TNSB, Rev. 3 (1990).",
               "$ Independent discretization. SI units: m, N, Pa, K increments.",
               "SOL 101","CEND",f"TITLE = NAFEMS LE{le} - {self.title}","SUBCASE 1","  SPC = 1",
               "  TEMP(LOAD) = 1" if self.temp else "  LOAD = 1",
               "  DISPLACEMENT = ALL","  STRESS = ALL","  SPCFORCES = ALL",
               "BEGIN BULK","PARAM,AUTOSPC,YES"]
        if self.t is not None:
            lines.append("PARAM,K6ROT,0.")
        lines.append(f"MAT1,1,{fmt(self.E)},,0.3"+(",,2.3E-4,0." if self.temp else ""))
        lines.append("PSOLID,1,1" if self.t is None else f"PSHELL,1,1,{fmt(self.t)},1,,1")
        lines.extend(self.systems)
        for i,p in self.nodes.items():
            lines.append(f"GRID,{i},,{xyz(p)}"+(f",{self.cds[i]}" if self.cds[i] else ""))
        for eid,conn in self.conn.items():
            card={3:"CTRIA3",4:"CQUAD4",6:"CPENTA",8:"CHEXA"}[len(conn)]
            lines.append(f"{card},{eid},1,"+",".join(map(str,conn[:6])))
            if len(conn)>6:
                lines.append("+,"+",".join(map(str,conn[6:])))
        for i,spc in self.fixed.items():
            if spc:
                lines.append(f"SPC1,1,{''.join(sorted(spc))},{i}")
        for card,loads in (("FORCE",self.forces),("MOMENT",self.moments)):
            for i,v in sorted(loads.items()):
                if np.linalg.norm(v)>1.e-12:
                    lines.append(f"{card},1,{i},0,1.,{xyz(v)}")
        for i,value in self.temp.items():
            lines.append(f"TEMP,1,{i},{fmt(value)}")
        lines.append("ENDDATA")
        (folder/"model.bdf").write_bytes(("\n".join(lines)+"\n").encode("ascii"))
        info=dict(id=f"NAFEMS_LE{le:02d}",title=self.title,mesh_parameter=self.n,
                  nodes=len(self.nodes),elements=len(self.conn),target_point_m=self.point,
                  selector=self.selector,elastic_modulus_pa=self.E,thickness_m=self.t,
                  force_N=sum(self.forces.values(),np.zeros(3)).tolist(),
                  moment_Nm=(sum(self.moments.values(),np.zeros(3))+
                      sum((np.cross(self.nodes[i],f) for i,f in self.forces.items()),np.zeros(3))).tolist())
        (folder/"observation.json").write_bytes((json.dumps(info,indent=2)+"\n").encode())


def ellipse(s,t):
    return ((2+1.25*s)*cos(pi*t/2),(1+1.75*s)*sin(pi*t/2))


def le1(n):
    m=Model(1,n,"Elliptic membrane",.1)
    g={}
    for i in range(n+1):
        for j in range(2*n+1):
            # Grade toward the inner edge and the major-axis end.
            x,y=ellipse((i/n)**1.5,(j/(2*n))**1.25)
            g[i,j]=m.node((x,y,0),"3456"+("1" if j==2*n else "2" if j==0 else ""))
    e={}
    for i in range(n):
        for j in range(2*n):
            e[i,j]=m.element(g[i,j],g[i+1,j],g[i+1,j+1],g[i,j+1])
    for j in range(2*n):
        a,b=g[n,j],g[n,j+1]
        x,y,_=m.nodes[b]-m.nodes[a]
        for k in (a,b):
            m.force(k,np.array([y,-x,0])*10.e6*m.t/2)
    # First two radial cell midpoints, linear extrapolation to D.
    h=1/(2**1.5)
    m.observe([2,0,0],"normal_y","membrane",[(e[0,0],1+h),(e[1,0],-h)])
    return m


def le2(n):
    m=Model(2,n,"Cylindrical bending patch",.01)
    g={}
    for i in range(n+1):
        t=pi*i/(6*n)
        for j in range(n+1):
            g[i,j]=m.node((cos(t),sin(t),.5*j/n),"123456" if i==0 else "345" if j in (0,n) else "")
            if i==n:
                m.force(g[i,j],(0,0,1000*.5/n*(.5 if j in (0,n) else 1)),True)
    for i in range(n):
        for j in range(n):
            m.element(g[i,j],g[i+1,j],g[i+1,j+1],g[i,j+1])
    obs=[(eid,1/(n*n)) for eid in m.conn]
    m.observe(None,"normal_x","upper",obs)
    return m


def le3(n):
    m=Model(3,n,"Closed hemispherical shell",.04,68.25e9)
    # Three conforming patches meet at the octant diagonal. No hole at the pole.
    ids={}
    def point(axis,i,j):
        key=[0,0,0]
        key[axis],key[(axis+1)%3],key[(axis+2)%3]=n,i,j
        if tuple(key) not in ids:
            v=np.array([tan(a*pi/(4*n)) for a in key])
            bc=("156" if key[0]==0 else "")+("246" if key[1]==0 else "")
            if key[:2]==[0,0]:
                bc+="3"
            ids[tuple(key)]=m.node(10*v/np.linalg.norm(v),bc)
        return ids[tuple(key)]
    for axis in range(3):
        for i in range(n):
            for j in range(n):
                m.element(*[point(axis,u,v) for u,v in [(i,j),(i+1,j),(i+1,j+1),(i,j+1)]])
    m.force(ids[n,0,0],(2000,0,0))
    m.force(ids[0,n,0],(0,-2000,0))
    m.point=[10,0,0]
    m.selector=dict(node=ids[n,0,0],dof=1)
    return m


def le5(n):
    m=Model(5,n,"Z-section cantilever in torsion",.1)
    g={}
    for i in range(5*n+1):
        for j in range(4*n+1):
            s=j/n
            y,z=(-1,s-1) if s<=1 else (s-2,0) if s<=3 else (1,s-3)
            g[i,j]=m.node((2*i/n,y,z),"123456" if i==0 else "")
    e={}
    for i in range(5*n):
        for j in range(4*n):
            e[i,j]=m.element(g[i,j],g[i+1,j],g[i+1,j+1],g[i,j+1])
    for j in range(n+1):
        f=600000/n*(.5 if j in (0,n) else 1)
        m.force(g[5*n,j],(0,0,-f))
        m.force(g[5*n,3*n+j],(0,0,f))
    # A lies on the bottom free edge, a quarter-span from the clamp.
    k=5*n//4
    m.observe([2.5,-1,-1],"normal_x","membrane",
              [(e[i,j],w) for i in (k-1,k) for j,w in ((0,.75),(1,-.25))])
    return m


def le6(n):
    m=Model(6,n,"Simply supported skew plate",.01)
    g={}
    for i in range(n+1):
        for j in range(n+1):
            bc="3" if i in (0,n) or j in (0,n) else ""
            if j==0:
                bc+=("12" if i==0 else "2" if i==n else "")
            g[i,j]=m.node(((i+sqrt(3)*j/2)/n,.5*j/n,0),bc)
    obs=[]
    for i in range(n):
        for j in range(n):
            face=[g[i,j],g[i+1,j],g[i+1,j+1],g[i,j+1]]
            eid=m.element(*face)
            m.pressure(face,-700)
            if i in (n//2-1,n//2) and j in (n//2-1,n//2):
                obs.append((eid,.25))
    m.observe([.5+sqrt(3)/4,.25,-.005],"major","lower",obs)
    return m


def pressure_vessel(le,n,shell=False):
    # A two-cell sector. Tangential displacement is zero on its radial cuts.
    # The meridian proceeds from the equatorial support to the pole.
    m=Model(le,n,"Pressure vessel with spherical head" if le==7 else "Re-entrant pressure head")
    a=radians(2/n)
    for k in (-1,1):
        m.systems.extend([f"CORD2R,{10+k},,0.,0.,0.,0.,0.,1.",
                          f"+,{xyz([cos(a),k*sin(a),0])}"])
    path=[]
    if le==7:
        t=.025
        for z in np.linspace(0,1.30,4*n,endpoint=False):
            path.append((1.,z,1.,0.))
        for z in np.linspace(1.30,1.4034,3*n,endpoint=False):
            path.append((1.,z,1.,0.))
        target=len(path)
        for z in np.linspace(1.4034,1.5,3*n,endpoint=False):
            path.append((1.,z,1.,0.))
        for u in np.linspace(0,pi/2,24*n+1):
            path.append((cos(u),1.5+sin(u),cos(u),sin(u)))
    else:
        t=.01
        for z in np.linspace(0,.5,10*n,endpoint=False):
            path.append((.25,z,1.,0.))
        # Tangency of the two circular arcs is 36.869898 degrees past crown.
        # D lies on the small arc, exactly 36 degrees past crown.
        join=asin(.6)
        for u in np.linspace(0,radians(126),20*n,endpoint=False):
            path.append((.1875+.0625*cos(u),.5+.0625*sin(u),cos(u),sin(u)))
        target=len(path)
        for u in np.linspace(radians(126),pi/2+join,n,endpoint=False):
            path.append((.1875+.0625*cos(u),.5+.0625*sin(u),cos(u),sin(u)))
        for u in np.linspace(join,0.,16*n+1):
            path.append((.25*sin(u),.75-.25*cos(u),-sin(u),cos(u)))
    g={}
    if shell:
        m.t=t
        for i,(r,z,nr,nz) in enumerate(path):
            if i==len(path)-1:
                node=m.node((0.,0.,z),"12456")
                for k in (-1,0,1):
                    g[i,k]=node
                continue
            for k in (-1,0,1):
                lock=("345" if i==0 else "")+("246" if k else "")
                g[i,k]=m.node((r*cos(k*a),r*sin(k*a),z),lock,10+k if k else 0)
        e={}
        for i in range(len(path)-1):
            for k in (-1,0):
                face=[g[i,k],g[i,k+1],g[i+1,k+1]]
                if i+2<len(path):
                    face.append(g[i+1,k])
                e[i,k]=m.element(*face)
                m.pressure(face,1.e6)
        r,z,nr,nz=path[target]
        prev=np.linalg.norm(np.subtract(path[target][:2],path[target-1][:2]))
        nxt=np.linalg.norm(np.subtract(path[target+1][:2],path[target][:2]))
        m.observe([r+t*nr/2,0,z+t*nz/2],"normal_y" if le==7 else "normal_x","upper",
                  [(e[i,k],w/2) for i,w in [(target-1,nxt/(prev+nxt)),(target,prev/(prev+nxt))]
                   for k in (-1,0)])
        return m
    for i,(r,z,nr,nz) in enumerate(path):
        for j in range(n+1):
            h=t*(j/n-.5)
            if i==len(path)-1:
                pole=m.node((0,0,z+h*nz),"12")
                for k in (-1,0,1):
                    g[i,j,k]=pole
            else:
                for k in (-1,0,1):
                    q=r+h*nr
                    g[i,j,k]=m.node((q*cos(k*a),q*sin(k*a),z+h*nz),
                                    ("3" if i==0 else "")+("2" if k else ""),10+k if k else 0)
    e={}
    for i in range(len(path)-1):
        for j in range(n):
            for k in (-1,0):
                def face(u):
                    idx=[g[i,u,k],g[i,u,k+1],g[i+1,u,k+1]]
                    if i+2<len(path):
                        idx.append(g[i+1,u,k])
                    return idx
                inner,outer=face(j),face(j+1)
                e[i,j,k]=m.element(*inner,*outer)
                if j==0:
                    m.pressure(inner,1.e6)
    r,z,nr,nz=path[target]
    # Interpolate between adjacent meridional centroids at D. Continue the
    # last two thickness-centroid values linearly to the outer fibre.
    def step(i):
        return np.linalg.norm(np.subtract(path[i+1][:2],path[i][:2]))
    frac=step(target-1)/(step(target-1)+step(target))
    samples=[(e[i,j,k],w*v*.5) for i,w in [(target-1,1-frac),(target,frac)]
             for j,v in [(n-1,1.5),(n-2,-.5)] for k in (-1,0)]
    m.observe([r+t*nr/2,0,z+t*nz/2],"szz" if le==7 else "syy","solid",samples)
    return m


def le7(n):
    return pressure_vessel(7,n,shell=True)


def le8(n):
    return pressure_vessel(8,n,shell=True)


def le10(n):
    m=Model(10,n,"Thick elliptic plate under pressure")
    g={}
    nr,nt=2*n,4*n
    for i in range(nr+1):
        for j in range(nt+1):
            x,y=ellipse((i/nr)**1.4,(j/nt)**1.3)
            for k in range(n+1):
                lock="2" if j==0 else "1" if j==nt else ""
                if i==nr:
                    lock+="12"+("3" if k==n//2 else "")
                g[i,j,k]=m.node((x,y,.3*(2*k/n-1)),lock)
    e={}
    for i in range(nr):
        for j in range(nt):
            for k in range(n):
                def face(u):
                    return [g[i,j,u],g[i+1,j,u],g[i+1,j+1,u],g[i,j+1,u]]
                e[i,j,k]=m.element(*face(k),*face(k+1))
                if k==n-1:
                    m.pressure(face(n),-1.e6)
    h=1/(2**1.4)
    m.observe([2,0,.3],"syy","solid",[(e[i,0,k],w*v) for i,w in [(0,1+h),(1,-h)]
              for k,v in [(n-1,1.5),(n-2,-.5)]])
    return m


def le11(n):
    m=Model(11,n,"Thermal expansion of a cylinder, taper and spherical segment")
    # Inner and outer meridians. Match nodes across the wall even though
    # the inner 45 degree and outer 30 degree arcs stop at different heights.
    path=[]
    for u in np.linspace(0.,1.,3*n,endpoint=False):
        path.append(((cos(pi*u/4),sin(pi*u/4)),(1.4*cos(pi*u/6),1.4*sin(pi*u/6))))
    for u in np.linspace(0.,1.,2*n,endpoint=False):
        path.append(((sqrt(.5),sqrt(.5)*(1-u)+1.39*u),(1.4*cos(pi/6)*(1-u)+u,.7+.69*u)))
    for y in np.linspace(1.39,1.79,n+1):
        path.append(((sqrt(.5),y),(1.,y)))
    g={}
    nt=2*n
    for i,(inner,outer) in enumerate(path):
        for j in range(n+1):
            r,y=np.array(inner)+(np.subtract(outer,inner))*j/n
            for k in range(nt+1):
                u=pi*k/(2*nt)
                bc=("2" if i in (0,len(path)-1) else "")+("3" if k==0 else "1" if k==nt else "")
                node=m.node((r*cos(u),y,r*sin(u)),bc)
                g[i,j,k]=node
                m.temp[node]=r+y
    e={}
    for i in range(len(path)-1):
        for j in range(n):
            for k in range(nt):
                def face(u):
                    return [g[i,j,u],g[i,j+1,u],g[i+1,j+1,u],g[i+1,j,u]]
                e[i,j,k]=m.element(*face(k),*face(k+1))
    m.observe([1.,0.,0.],"syy","solid",[(e[0,j,0],w) for j,w in ((0,1.5),(1,-.5))])
    return m



def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output-dir",type=Path,required=True)
    parser.add_argument("--only",type=int,nargs="+",choices=list(LEVELS))
    args=parser.parse_args()
    for le in args.only or LEVELS:
        for index,n in enumerate(LEVELS[le]):
            model=globals()[f"le{le}"](n)
            folder=args.output_dir/f"NAFEMS_LE{le:02d}"
            if index<2:
                folder=folder/"convergence"/("coarse" if index==0 else "medium")
            model.write(folder)
            if le in (7,8):
                level=("coarse","medium","fine")[index]
                solid=args.output_dir/f"NAFEMS_LE{le:02d}"/"diagnostics"/f"solid_{level}"
                pressure_vessel(le,n).write(solid)


if __name__=="__main__":
    main()
