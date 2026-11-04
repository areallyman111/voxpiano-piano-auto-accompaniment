"""Compare slim-RTL harmony rules vs delivery_short golden (chords + accomp).
Reports whether diffs are numeric-only or change performance events.
"""
import sys, json, math, copy, importlib.util
from pathlib import Path
from unittest.mock import patch
import builtins, io, os

SHORT = Path(__file__).resolve().parents[1] / "delivery_short"
QONE = 1 << 24
R_24K, R_15H, R_800 = 699, 11185, 20972
HIST_N = 16
NAMES = ['C','C#','D','Eb','E','F','F#','G','Ab','A','Bb','B']
QNAMES = ['','m','sus4','7','maj7','m7']

def load(name, path):
    s = importlib.util.spec_from_file_location(name, path)
    m = importlib.util.module_from_spec(s); sys.modules[name]=m; s.loader.exec_module(m); return m

def exp1(x, recip):
    zz = x * recip
    return 0 if zz > QONE else QONE - zz

def load_cand(idx):
    r, q = divmod(idx, 6)
    pcs = {r}; pc0=r; has3=False; ext=False; npcs=3; pc1=pc3=0; extra=0
    if q==0: pcs|={ (r+4)%12,(r+7)%12}; pc1=(r+4)%12; extra=pc1
    elif q==1: pcs|={(r+3)%12,(r+7)%12}; pc1=(r+3)%12; extra=pc1
    elif q==2: pcs|={(r+5)%12,(r+7)%12}; pc1=(r+5)%12; extra=pc1; ext=True
    elif q==3: pcs|={(r+4)%12,(r+7)%12,(r+10)%12}; pc1=(r+4)%12; pc3=(r+10)%12; has3=True; npcs=4; extra=pc3; ext=True
    elif q==4: pcs|={(r+4)%12,(r+7)%12,(r+11)%12}; pc1=(r+4)%12; pc3=(r+11)%12; has3=True; npcs=4; extra=pc3; ext=True
    else: pcs|={(r+3)%12,(r+7)%12,(r+10)%12}; pc1=(r+3)%12; pc3=(r+10)%12; has3=True; npcs=4; extra=pc3; ext=True
    return dict(id=idx, symbol=NAMES[r]+QNAMES[q], root=r, pcs=pcs, bass=48+r,
                pc0=pc0, pc1=pc1, pc3=pc3, has3=has3, npcs=npcs, extra=extra, ext=ext)

def mconf(p, mel):
    for m in mel:
        d = abs(p-m)
        if p>=m or d in (1,2,13): return True
    return False

class SlimHarmony:
    """Mirrors candidate_summer_b_variety_c1i0/gw_proj/rtl_b/b_harmony_soft.v scoring."""
    def __init__(self):
        self.now=0; self.hist=[]; self.key_mass=[0]*12; self.anchor=None
        self.selected=None; self.active={}; self.mel=set(); self.last_end=-10000
        self.last_i1=64; self.changes=[]

    def on_event(self, t, is_on, midi):
        dt = t - self.now
        if dt:
            dec = exp1(dt, R_24K)
            self.key_mass = [(x*dec)>>24 for x in self.key_mass]
        self.now = t
        if is_on:
            if self.anchor is None: self.anchor = midi % 12
            self.hist.append(dict(midi=midi, on=t, off=None))
            if len(self.hist) > HIST_N: self.hist = self.hist[-HIST_N:]
            self.key_mass[midi%12] += QONE
            self.active[midi]=t; self.mel.add(midi)
        else:
            self.active.pop(midi, None); self.mel.discard(midi)
            for n in reversed(self.hist):
                if n['midi']==midi and n['off'] is None:
                    n['off']=t; self.last_end=t; break

    def decide(self, t):
        mass=[0]*12; current=[0]*12
        for n in self.hist:
            end = t if n['off'] is None else n['off']
            if n['off'] is not None and t-n['off']>12000: continue
            dur = max(0, end-n['on'])
            base = (12*QONE)//100 + (min(dur,1500)*QONE)//1000
            w = (base * exp1(0 if n['off'] is None else (t-n['off']), R_15H)) >> 24
            mass[n['midi']%12] += w
            if n['off'] is None:
                e = exp1(dur, R_800)
                cur = (15*QONE)//100 + ((((85*QONE)//100)*(QONE-e))>>24)
                current[n['midi']%12] += cur
        best=None; prior=None
        for idx in range(72):
            c = load_cand(idx)
            allow=True
            if c['ext']:
                allow = mass[c['extra']] >= (35*QONE)//100
                core=sum(1 for p in c['pcs'] if p!=c['extra'] and mass[p]>=(20*QONE)//100)
                if core<2: allow=False
            if not allow: continue
            # preview: two roles sequential min cost 60..71
            prev_cost=0
            for role in (1,2):
                scan_best=None
                for p in range(60,72):
                    if (p%12) not in c['pcs']: continue
                    if p-c['bass']<5: continue
                    if mconf(p, self.mel): continue
                    d=abs(p-self.last_i1)
                    sc0 = d*((12*QONE)//100) + abs(p-64)*((6*QONE)//100)
                    if scan_best is None or sc0<scan_best: scan_best=sc0
                prev_cost += scan_best if scan_best is not None else 5*QONE
            sm=sum(mass)+1; scu=sum(current)+1
            support=sum(mass[p] for p in c['pcs']); present=sum(current[p] for p in c['pcs'])
            support = support // ((sm>>8)+1)
            present = present // ((scu>>8)+1)
            voice = (40*QONE)//1000 if prev_cost > 5*QONE else 0
            sc = support + present
            if sc>voice: sc-=voice
            else: sc=0
            if c['ext'] and sc>(45*QONE)//1000: sc-=(45*QONE)//1000
            row=dict(c=c, sc=sc)
            if best is None or sc>best['sc']: best=row
            if self.selected is not None and c['symbol']==self.selected: prior=row
        prev_sel=self.selected
        if not self.hist or (not self.active and t-self.last_end>=1500):
            chosen=None
        elif prior is not None and best is not None and best['sc'] < prior['sc'] + (7*QONE)//100:
            chosen=prev_sel
        elif best is not None:
            chosen=best['c']['symbol']
            self.last_i1 = 60 + best['c']['pc1']  # rough like RTL
        else:
            chosen=prev_sel
        self.selected=chosen
        if prev_sel!=chosen:
            payload=None
            if chosen:
                payload=next(load_cand(i) for i in range(72) if load_cand(i)['symbol']==chosen)
            self.changes.append((t, 'chord' if chosen else 'chord_end', chosen, payload))
            return self.changes[-1]
        return None

def run_slim_chords(events, horizon=12000):
    h=SlimHarmony(); out=[]
    i=0; t=0
    # clock every 10ms; decide every 250ms like RTL tick250
    while t<=horizon:
        while i<len(events) and events[i][0]<=t:
            ts,k,p=events[i]; i+=1
            h.on_event(ts, k=='on', p)
        if t%250==0:
            r=h.decide(t)
            if r: out.append(r)
        t+=10
    return out

def main():
    events=json.loads((SHORT/'short_input_events.json').read_text(encoding='utf-8'))
    gold_ch=json.loads((SHORT/'short_chord_timeline.json').read_text(encoding='utf-8'))
    gold_acc=json.loads((SHORT/'short_acc_events.json').read_text(encoding='utf-8'))

    slim=run_slim_chords(events)
    gold=[(int(g['t']), 'chord' if g['symbol'] else 'chord_end', g['symbol']) for g in gold_ch]
    slim_t=[(t,k,s) for t,k,s,_ in slim]
    print('=== CHORD STREAM ===')
    print('gold', len(gold), 'slim', len(slim_t))
    # substantive: (t, symbol) pairs
    gset=[(t,s) for t,_,s in gold]
    sset=[(t,s) for t,_,s in slim_t]
    # align by time
    gt={t:s for t,_,s in gold}; st={t:s for t,_,s in slim_t}
    times=sorted(set(gt)|set(st))
    mism=[]
    for t in times:
        if gt.get(t)!=st.get(t):
            mism.append((t, gt.get(t), st.get(t)))
    print('time_mismatches', len(mism))
    for row in mism[:20]:
        print('  ', row)

    # Full accepted variety for accomp gold already known.
    # Drive accepted variety path but replace harmony via feeding — use Controller as-is for baseline.
    # For slim-driven accomp: run variety Controller is hard to inject chords.
    # Instead: if chords mismatch, report RULE change; then fix harmony.
    # If chords match, run exact variety → acc must match.

    chord_perf_changed = len(mism)>0
    report=dict(
        chord_perf_changed=chord_perf_changed,
        n_gold_chords=len(gold), n_slim_chords=len(slim_t),
        mismatches=mism[:50],
        diagnosis=('slim scoring/state rules change chord timeline (not mere Q noise)'
                   if chord_perf_changed else
                   'chord performance events match; numeric internals may still differ')
    )
    (SHORT/'slim_vs_gold_chords.json').write_text(json.dumps(report, ensure_ascii=False, indent=2)+'\n', encoding='utf-8')
    print(json.dumps({k:report[k] for k in ('chord_perf_changed','n_gold_chords','n_slim_chords','diagnosis')}, ensure_ascii=False))
    return 0 if not chord_perf_changed else 2

if __name__ == '__main__':
    sys.exit(main())
