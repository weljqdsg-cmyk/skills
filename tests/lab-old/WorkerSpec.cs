using System;
using System.IO;
using System.Linq;
using System.Text;
using System.Reflection;
using System.IO.Compression;
using System.Collections.Generic;

namespace LabOld.Offline {
 internal static class SpecTests {
  static int count;
  static string home;
  static void Yes(bool z,string reason){if(!z)throw new Exception(reason);++count;}
  static void No(Action a,string reason){try{a();}catch(InvalidDataException){count++;return;}throw new Exception(reason);}
  static void Set(string k,object v){typeof(Job).GetField(k,BindingFlags.Static|BindingFlags.NonPublic).SetValue(null,v);}
  static void Call(string k){try{typeof(Job).GetMethod(k,BindingFlags.Static|BindingFlags.NonPublic).Invoke(null,null);}catch(TargetInvocationException e){throw e.InnerException;}}
  static Request FluentReq(string id){return new Request{target="TEST-NODE",account="tester",id=id,engine="Fluent",entry="solve.jou",model="3ddp",program=@"C:\Example\ANSYS Inc\v221\fluent\ntbin\win64\fluent.exe",version="22.1.0",cores=20,hash=new string('F',64),inputBytes=10,files=new[]{"out/history.csv","温度.txt"}};}
  public static int Main(){
    string root=AppDomain.CurrentDomain.BaseDirectory;
    home=Path.Combine(root,Guid.NewGuid().ToString("N"));
    Job.Make(home);
    string work=Path.Combine(home,"work"),box=Path.Combine(home,"export");
    Job.Make(work);Job.Make(box);
    string id="ld-20270101-120000-0123456789ab";
    foreach(string name in new[]{"fl_mpi2610","fluent_mpi","fluent","cortex","MATLAB","fluent_mpi221"})Yes(Job.BusyName(name),name);
    foreach(string name in new[]{"notfluent","explorer","powershell","matlab-not-used"})Yes(!Job.BusyName(name),name);
    Yes(Job.CanSubmit(0x2800),"explicit");Yes(!Job.CanSubmit(0x2000),"restricted");Yes(!Job.CanSubmit(0),"unspecified");
    var f=FluentReq(id); Job.Validate(f,id);
    Yes(Job.Options(f,work)=="3ddp -g -t20 -wait -i solve.jou","args");
    foreach(string model in new[]{"2d","2ddp","3d","3ddp"}){
       f.model=model;
       foreach(int cores in new[]{1,2,20,48}){f.cores=cores;Job.Validate(f,id);count++;}
    }
    f.cores=49;No(()=>Job.Validate(f,id),"cores");f=FluentReq(id);f.entry="solve.jou -extra";No(()=>Job.Validate(f,id),"entry");
    f=FluentReq(id);f.program="not-fluent.exe";No(()=>Job.Validate(f,id),"program");
    f=FluentReq(id);f.engine="MATLAB";f.model=null;f.entry="batch_test.m";f.cores=1;f.program=@"C:\Program Files\MATLAB\R2021b\bin\matlab.exe";f.version="9.11.0.1687835";Job.Validate(f,id);
    Yes(Job.Options(f,work).EndsWith("-batch batch_test"),"MATLAB argv");
    f.entry="foo().m"; No(()=>Job.Validate(f,id),"MATLAB input");
    foreach(string file in new[]{"a.txt","out/log.csv","温度/汇总.csv","result (1).png","residual.trn","a.JPEG","reports/a.rpt","active.set"})
       Yes(Job.Allowed(file),"accept "+file);
    foreach(string file in new[]{"../x.txt","/foo.txt","x//y.txt","file.mat","x.cas","a.cas.h5","abc.dat.h5","trial.h5.csv","data.mat.log","x/../b.out","abc.zip","a.vbs","x.exe.txt","file.key","id_rsa.txt","authorized_keys.txt","con.txt","com1.json","trial.cmd","mesh.msh","X/aux.txt","a*.csv","s.ps1","a:b.log","dir\\x.out","a.cmd.txt","a.txt\n","ld.stdout.log","x/.git/file.txt","x. /y.csv"," .txt","x.dll","a.ps1.png","foo.tar.gz","foo.xlsx","input.cas.txt"})Yes(!Job.Allowed(file),"deny "+file);
    var probe=new Request{target="TEST-NODE",account="tester",engine="Probe",id=id,entry="",cores=1,program="",files=new[]{"summary.csv"}};
    Job.Validate(probe,id);probe.program="cmd.exe";No(()=>Job.Validate(probe,id),"not probe");
    f=FluentReq(id);f.files=new[]{"out/history.csv","out/HISTORY.csv"};No(()=>Job.Validate(f,id),"dup");
    string raw=Path.Combine(work,"ld.stdout.log");
    byte[] demo=Enumerable.Range(0,151231).Select(x=>(byte)(x%251)).ToArray();
    File.WriteAllBytes(raw,demo);Yes(Job.Tail(raw,Job.MaxLog).SequenceEqual(demo.Skip(demo.Length-Job.MaxLog)),"tail");
    string q=Path.Combine(work,"atomic.txt");Job.Atomic(q,Job.Utf.GetBytes("a"));Job.Atomic(q,Job.Utf.GetBytes("b"));
    Yes(File.ReadAllText(q)=="b","replace");
    byte[] output; Yes(Job.CaptureSmall(q,0,out output)=="total_limit","total");
    string fat=Path.Combine(work,"testbig.csv");
    using(var os=File.OpenWrite(fat)){os.SetLength(Job.MaxEach+1);}
    Yes(Job.CaptureSmall(fat,Job.MaxAll,out output)=="file_limit" && output==null,"per");
    Yes(Job.CaptureSmall(Path.Combine(work,"missing.csv"),Job.MaxAll,out output)=="missing","missing");
    using(var os=File.OpenWrite(fat)){os.SetLength(0);}
    string zip=Path.Combine(home,"input.zip");
    using(var z=ZipFile.Open(zip,ZipArchiveMode.Create)){
       z.CreateEntry("out/");
       using(var writer=new StreamWriter(z.CreateEntry("solve.jou").Open(),Job.Utf)){writer.Write("/exit yes\n");}
    }
    f=FluentReq(id);
    using(var s=File.OpenRead(zip))f.hash=Job.Hash(s);
    Set("home",home);Set("work",work);Set("box",box);Set("request",f);
    File.Move(raw,Path.Combine(home,"sample.bin"));
    Call("Extract");Yes(File.ReadAllText(Path.Combine(work,"solve.jou"))=="/exit yes\n","extracted");
    File.Move(Path.Combine(home,"sample.bin"),raw);
    File.WriteAllText(Path.Combine(work,"out","history.csv"),"n,x\n1,23\n",Job.Utf);
    File.WriteAllText(Path.Combine(work,"温度.txt"),"约 20 ℃",Job.Utf);
    File.WriteAllText(Path.Combine(work,"private.dat.h5"),"synthetic-stays-local",Job.Utf);
    Call("Collect");Yes(Directory.GetFiles(box).Length==3,"allowlisted only");
    Yes(new FileInfo(Path.Combine(box,"ld.stdout.log")).Length==131072,"capped log");
    Yes(!File.Exists(Path.Combine(box,"private.dat.h5"))&&File.Exists(Path.Combine(work,"private.dat.h5")),"native retained");
    Yes(File.ReadAllText(Path.Combine(box,"out02.txt"))=="约 20 ℃","unicode report");
    using(var z=ZipFile.Open(zip,ZipArchiveMode.Create)){z.CreateEntry("../x.out");}
    using(var s=File.OpenRead(zip))f.hash=Job.Hash(s);
    No(()=>Call("Extract"),"reject path traversal");
    Console.WriteLine("QA_OK checks="+count+" folder="+Path.GetFileName(home));return 0;
  }
 }
}
