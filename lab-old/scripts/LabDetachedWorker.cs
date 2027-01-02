// One requested job. No background service, inbox commands, scheduler, saved login, or network listener.
using System;
using System.IO;
using System.Collections.Generic;
using System.Diagnostics;
using System.Threading;
using System.Text;
using System.Text.RegularExpressions;
using System.Linq;
using System.Security.Cryptography;
using System.Security.Principal;
using System.Web.Script.Serialization;
using System.Globalization;
using System.Threading.Tasks;
using System.IO.Compression;
using System.Runtime.InteropServices;

namespace LabOld.Offline {
  public sealed class Request {
    public string id, engine, entry, model, program, version, hash;
    public string[] files;
    public long inputBytes;
    public int cores;
    public string target,account;
  }
  public sealed class Item {
    public string file, name, sha256;
    public long bytes;
    public bool tail;
  }
  internal static class Job {
    internal const int MaxEach=5242880, MaxAll=20971520, MaxLog=131072;
    internal static readonly UTF8Encoding Utf=new UTF8Encoding(false,true);
    internal static readonly JavaScriptSerializer Json=new JavaScriptSerializer{ MaxJsonLength=524288, RecursionLimit=20 };
    static string home, work, box, id, started, stage, token;
    static Request request;
    static int self, child, steps;
    static long ticks, childTicks;
    static bool copied;
    static readonly List<Item> result=new List<Item>();
    static readonly List<string> rejected=new List<string>();
    // Discovery is corroborated on the server. PATH alone is not a trusted registration.
    internal static bool ProgramName(Request a){
      if(a==null || !Is(a.program,@"[A-Za-z]:\\[a-zA-Z0-9 ._\\()-]+\.exe") ||
         !String.Equals(Path.GetFullPath(a.program),a.program,StringComparison.OrdinalIgnoreCase))return false;
      string suffix=a.engine=="MATLAB"?@"\bin\matlab.exe":@"\fluent\ntbin\win64\fluent.exe";
      return a.program.EndsWith(suffix,StringComparison.OrdinalIgnoreCase);
    }
    static bool InstalledProgram(Request a){
      if(!ProgramName(a))return false;
      Func<string,bool> matches=p=>String.Equals(p,a.program,StringComparison.OrdinalIgnoreCase);
      string pf=Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles).TrimEnd('\\')+@"\";
      if(a.program.StartsWith(pf,StringComparison.OrdinalIgnoreCase)){
        string sub=a.program.Substring(pf.Length);
        if(a.engine=="MATLAB" && Is(sub,@"(?i:MATLAB\\R[0-9]{4}[ab]\\bin\\matlab\.exe)"))return true;
        if(a.engine=="Fluent" && Is(sub,@"(?i:ANSYS Inc\\v[0-9]+\\fluent\\ntbin\\win64\\fluent\.exe)"))return true;
      }
      if(a.engine=="Fluent"){
        var vars=Environment.GetEnvironmentVariables(EnvironmentVariableTarget.Machine);
        foreach(string name in vars.Keys){
          if(!Is(name,"(?i:AWP_ROOT[0-9]+)"))continue;
          string p=vars[name] as string;
          if(!String.IsNullOrEmpty(p) && matches(Path.Combine(p,@"fluent\ntbin\win64\fluent.exe")))return true;
        }
      }else if(a.engine=="MATLAB"){
        using(var roots=Microsoft.Win32.Registry.LocalMachine.OpenSubKey(@"SOFTWARE\MathWorks\MATLAB")){
          if(roots!=null)foreach(string n in roots.GetSubKeyNames())using(var entry=roots.OpenSubKey(n)){
            string p=entry==null?null:entry.GetValue("MATLABROOT") as string;
            if(!String.IsNullOrEmpty(p) && matches(Path.Combine(p,@"bin\matlab.exe")))return true;
          }
        }
      }
      return false;
    }
    internal static bool BusyName(string name){
      return Is(name,@"(?i:MATLAB(?:Window)?|fluent|fl(?:uent)?_mpi[a-z0-9_]*|fl[0-9]+[a-z0-9_]*|cortex|fluent_[a-z0-9_]+)");
    }
    static void CheckCapacity(){
      Check(request.cores<=Environment.ProcessorCount,"CORE_LIMIT");
      var processes=Process.GetProcesses();
      try{
        foreach(var p in processes){
          string n;
          try{n=p.ProcessName;}catch(InvalidOperationException){continue;}
          Check(!BusyName(n),"SERVER_BUSY");
        }
      }finally{foreach(var p in processes)p.Dispose();}
    }
    static void CheckOwner(){
      using(WindowsIdentity wi=WindowsIdentity.GetCurrent()){
        Check(!new WindowsPrincipal(wi).IsInRole(WindowsBuiltInRole.Administrator),"ORDINARY_ACCOUNT");
      }
      string owner=Environment.UserName;
      string profile=Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
      string me=System.Reflection.Assembly.GetExecutingAssembly().Location;
      Check(!String.IsNullOrEmpty(profile) && String.Equals(Path.Combine(profile,"cases"),Path.GetDirectoryName(home),StringComparison.OrdinalIgnoreCase)
         && String.Equals(Path.Combine(home,"LabDetachedWorker.exe"),me,StringComparison.OrdinalIgnoreCase)
         && String.Equals(owner,request.account,StringComparison.OrdinalIgnoreCase)
         && String.Equals(Environment.MachineName,request.target,StringComparison.OrdinalIgnoreCase)
         && Is(owner,@"[A-Za-z0-9][A-Za-z0-9_.-]{0,19}") && !Is(owner,@"(?i:Administrator|Guest|SYSTEM)"),"SERVER_ONLY");
      using(var proc=Process.GetCurrentProcess()){Check(proc.SessionId==0 && IntPtr.Size==8,"SERVER_SESSION");}
      Plain(me);
      if(request.engine!="Probe"){
        Check(InstalledProgram(request),"SOLVER_NOT_REGISTERED");
        Plain(request.program);
        Check(FileVersionInfo.GetVersionInfo(request.program).ProductVersion==request.version,"VERSION");
      }
    }
    static void CheckIndependent(){
      bool attached;
      using(var proc=Process.GetCurrentProcess()){
        Check(IsProcessInJob(proc.Handle,IntPtr.Zero,out attached) && !attached,"NOT_INDEPENDENT");
      }
    }
    // A named mutex exists only during this job in the server's non-interactive session.
    // Other Windows users may receive AccessDenied on this mutex. That also means busy.
    static Mutex slot;
    static void TakeSlot(){
      bool acquired=false;
      try {
        slot=new Mutex(false,@"Local\LabOldComputeAdmissionV2");
        try{acquired=slot.WaitOne(0);}catch(AbandonedMutexException){acquired=true;}
      }catch(UnauthorizedAccessException){throw new InvalidDataException("SERVER_BUSY");}
      Check(acquired,"SERVER_BUSY");
    }
    static void ReleaseSlot(){
      if(slot!=null){
        try{slot.ReleaseMutex();}catch(ApplicationException){}
        slot.Dispose();slot=null;
      }
    }
    static string Utc(){return DateTime.UtcNow.ToString("o",CultureInfo.InvariantCulture);}
    internal static bool Is(string text,string regex){return text!=null && Regex.IsMatch(text,@"\A(?:"+regex+@")\z",RegexOptions.CultureInvariant);}
    internal static void Check(bool ok,string why){if(!ok)throw new InvalidDataException(why);}
    internal static string Hash(Stream stream){using(var s=SHA256.Create())return BitConverter.ToString(s.ComputeHash(stream)).Replace("-","");}
    static string HashFile(string p){using(var s=File.OpenRead(p))return Hash(s);}
    internal static void Plain(string p){
      string x=Path.GetFullPath(p);
      while(!String.IsNullOrEmpty(x)){
        Check((File.GetAttributes(x)&FileAttributes.ReparsePoint)==0,"LINK");
        x=Path.GetDirectoryName(x);
      }
    }
    internal static void Make(string p){Plain(Path.GetDirectoryName(p));Directory.CreateDirectory(p);Plain(p);}
    internal static void Atomic(string p,byte[] b) {
      Plain(Path.GetDirectoryName(p));
      if(File.Exists(p)){ Plain(p); if(new FileInfo(p).Length==b.Length && File.ReadAllBytes(p).SequenceEqual(b))return; }
      string t=Path.Combine(Path.GetDirectoryName(p),".ld-"+Guid.NewGuid().ToString("N")+".tmp");
      using(var f=new FileStream(t,FileMode.CreateNew,FileAccess.Write,FileShare.None)){f.Write(b,0,b.Length);f.Flush(true);}
      if(File.Exists(p)){Plain(p);File.Replace(t,p,null);}else File.Move(t,p);
    }
    static bool AllowedPart(string part) {
      return part.Length>0 && part.Length<=98 && !part.StartsWith(".") && !part.StartsWith(" ") &&
        !part.EndsWith(" ") && !part.EndsWith(".") && Is(part,@"[a-zA-Z0-9_ .()\-\u3400-\u9fff]+") &&
        !Is(part,@"(?i:con|nul|prn|aux|com[0-9]|lpt[0-9])(?: *\..*)?");
    }
    internal static bool Allowed(string path){
      return path!=null && path.Length<=145 && path.Split('/').All(AllowedPart) &&
        Is(Path.GetExtension(path),@"(?i:\.(?:csv|tsv|json|txt|out|log|trn|rpt|png|jpg|jpeg|set))") &&
        !Is(path,@"(?i:.*\.(?:cas|dat|msh|h5|mat|zip|exe|dll|ps1|bat|cmd|vbs|pem|key|pfx|stl|step)(?:\..+)?)") &&
        !Is(path,@"(?i:ld\..+|lc\..+|.*(?:^|/)(?:credentials|authorized_keys|known_hosts|id_rsa|id_ed25519)(?:\..+)?)");
    }
    internal static void Validate(Request a,string key) {
      Check(a!=null && Is(key,@"ld-[0-9]{8}-[0-9]{6}-[0-9a-f]{12}") && a.id==key,"JOB_ID");
      Check(a.files!=null && a.files.Length<=32 && a.files.All(Allowed) &&
          a.files.Distinct(StringComparer.OrdinalIgnoreCase).Count()==a.files.Length,"OUTPUT_NAME");
      Check(Is(a.account,@"[A-Za-z0-9][A-Za-z0-9_.-]{0,19}") &&
         Is(a.target,@"[a-zA-Z0-9][A-Za-z0-9_-]{0,62}"),"TARGET");
      if(a.engine=="Probe"){
        Check(String.IsNullOrEmpty(a.entry)&&String.IsNullOrEmpty(a.program)&&a.cores==1&&
        a.inputBytes==0 && String.IsNullOrEmpty(a.model) && String.IsNullOrEmpty(a.version) && String.IsNullOrEmpty(a.hash) && a.files.SequenceEqual(new[]{"summary.csv"}),"PROBE_ONLY"); return;
      }
      Check(Is(a.hash,"[A-F0-9]{64}") && a.inputBytes>0 && a.inputBytes<=128L*1024*1024*1024,"INPUT");
      Check(!String.IsNullOrWhiteSpace(a.version) && !String.IsNullOrWhiteSpace(a.entry) && a.entry.Length<=95 && AllowedPart(a.entry),"ENTRY");
      if(a.engine=="MATLAB"){
        Check(ProgramName(a)&&String.IsNullOrEmpty(a.model)&&a.cores==1&&Is(a.entry,@"[A-Za-z][A-Za-z0-9_]{0,62}\.m"),"MATLAB");
      }else{
        Check(a.engine=="Fluent" && ProgramName(a) && Is(a.model,@"[23]d(?:dp)?") &&
          Is(a.entry,@"[A-Za-z0-9_][A-Za-z0-9_.-]*\.jou") && a.cores>=1&&a.cores<=48,"FLUENT");
      }
    }
    internal static string Options(Request v,string path) {
      return v.engine=="MATLAB"?"-wait -nosplash -noFigureWindows -singleCompThread -sd \""+path+"\""+
        " -logfile ld.matlab.log -batch "+Path.GetFileNameWithoutExtension(v.entry):
        v.model+" -g -t"+v.cores+" -wait -i "+v.entry;
    }
    static void Extract(){
      string archive=Path.Combine(home,"input.zip");
      Plain(archive);
      using(var f=File.OpenRead(archive)){
        Check(Hash(f)==request.hash,"ARCHIVE_HASH"); f.Position=0;
        using(var zip=new ZipArchive(f,ZipArchiveMode.Read,true,Utf)){
          Check(zip.Entries.Count>0 && zip.Entries.Count<=100000,"FILE_COUNT");
          long used=0;
          string prefix=work+Path.DirectorySeparatorChar;
          foreach(var part in zip.Entries){
            string rel=part.FullName.TrimEnd('/');
            Check(!String.IsNullOrEmpty(rel) && rel.Length<=165 && !rel.Contains(":") && !rel.Contains("\\") &&
              !rel.Split('/').Any(s=>s==""||s=="."||s==".."||s.Trim()!=s||s.EndsWith(".")||
                s.IndexOfAny(Path.GetInvalidFileNameChars())!=-1 || Is(s,@"(?i:con|nul|prn|aux|com[0-9]|lpt[0-9])(?: *\..*)?")),"ZIP_PATH");
            string target=Path.GetFullPath(Path.Combine(work,rel));
            Check(target.StartsWith(prefix,StringComparison.OrdinalIgnoreCase) && target.Length<=246,"ZIP_ESCAPE");
            if(part.FullName.EndsWith("/")){MakeParents(target);continue;}
            checked {used+=part.Length;} Check(used<=request.inputBytes,"ZIP_SIZE");
            MakeParents(Path.GetDirectoryName(target));
            using(var input=part.Open())using(var output=new FileStream(target,FileMode.CreateNew,FileAccess.Write,FileShare.None)){
              byte[] chunk=new byte[65536];int count;
              while((count=input.Read(chunk,0,chunk.Length))>0){Check(output.Length+count<=part.Length,"ZIP_LENGTH");output.Write(chunk,0,count);}
              Check(output.Length==part.Length,"ZIP_LENGTH");
            }
          }
          Check(used==request.inputBytes,"INPUT_SIZE");
        }
      }
      Plain(Path.Combine(work,request.entry));
      foreach(string path in request.files.Concat(new[]{"ld.stdout.log","ld.stderr.log","ld.matlab.log"})){
        Check(!File.Exists(Path.Combine(work,path))&&!Directory.Exists(Path.Combine(work,path)),"STALE_OUTPUT");
      }
      // Delete only this application's hash-verified staging copy after successful extraction.
      Plain(archive); if(String.Equals(archive,Path.Combine(home,"input.zip"),StringComparison.Ordinal))File.Delete(archive);
    }
    static void MakeParents(string path) {
      if(!Directory.Exists(path)){MakeParents(Path.GetDirectoryName(path));Make(path);}else Plain(path);
    }
    internal static byte[] Tail(string file,int max) {
      Plain(file);
      using(var src=new FileStream(file,FileMode.Open,FileAccess.Read,FileShare.ReadWrite|FileShare.Delete)){
        long end=src.Length;
        int len=(int)Math.Min((long)max,end); byte[] bytes=new byte[len];
        src.Position=end-len; int m=0; while(m<len){int n=src.Read(bytes,m,len-m);if(n==0)break;m+=n;}
        if(m!=len)Array.Resize(ref bytes,m);return bytes;
      }
    }
    static void WriteBox(string f,byte[] b){
      Atomic(Path.Combine(box,f),b);
    }
    static void AddItem(string file,string name,byte[] b,bool tail) {
      WriteBox(file,b);
      using(var stream=new MemoryStream(b))result.Add(new Item{file=file,name=name,sha256=Hash(stream),bytes=b.Length,tail=tail});
    }
    static void Logs(bool final) {
      foreach(string file in new[]{"ld.stdout.log","ld.stderr.log","ld.matlab.log"}){
        string path=Path.Combine(work,file);
        if(!File.Exists(path))continue;
        try {
          byte[] bytes=Tail(path,MaxLog);
          if(final)AddItem(file,file,bytes,new FileInfo(path).Length>bytes.Length);else WriteBox(file,bytes);
        }catch(Exception){if(final)rejected.Add(file+"|unavailable");}
      }
    }
    internal static string CaptureSmall(string path, long allowance, out byte[] bytes) {
      bytes=null;
      if(!File.Exists(path))return "missing"; Plain(path);
      using(var source=new FileStream(path,FileMode.Open,FileAccess.Read,FileShare.Read)){
        if(source.Length>MaxEach)return "file_limit";
        if(source.Length>allowance)return "total_limit";
        int n=(int)source.Length; bytes=new byte[n];int pos=0;
        while(pos<n){int j=source.Read(bytes,pos,n-pos);if(j<=0)return "changed";pos+=j;}
        if(source.Length!=n)return "changed";
      }
      return null;
    }
    static void Collect(){
      Logs(true);
      int n=0;
      foreach(string name in request.files){
        ++n;
        try {
          byte[] data;
          string issue=CaptureSmall(Path.Combine(work,name), MaxAll-result.Sum(x=>x.bytes),out data);
          if(issue!=null){rejected.Add(name+"|"+issue);continue;}
          string file="out"+n.ToString("D2")+Path.GetExtension(name).ToLowerInvariant();
          AddItem(file,name,data,false);
        }catch(Exception){rejected.Add(name+"|unavailable");}
      }
      copied=true;
    }
    static byte[] Record(string state,int? exit,string reason){
      return Utf.GetBytes(Json.Serialize(new {schema=1,job=id,token=token,engine=request.engine,started=started,
        updated=Utc(),pid=self,ticks=ticks,solverPid=child,solverTicks=childTicks,phase=state,code=exit,
        step=steps,stage=stage,reason=reason,exported=copied,delivery="SFTP",independent=true,items=result.ToArray(),skipped=rejected.ToArray()}));
    }
    static void State(string state,int? exit,string reason) {
      byte[] data=Record(state,exit,reason);
      Atomic(Path.Combine(home,"state.json"),data);
    }
    // The test math is deliberately a separate child. It exercises the same pipes as the real solvers.
    static int MathOnly(){
      long sum=0;
      var csv=Path.Combine(work,"summary.csv");
      Check(!File.Exists(csv),"STALE_PROBE");
      for(int i=1;i<=30;++i){
        for(int m=(i-1)*10000+1;m<=i*10000;m++)sum+=m;
        Console.WriteLine(Utc()+"  n="+i*10000+"  total="+sum);
        Console.Out.Flush();Thread.Sleep(1000);
      }
      Check(sum==45000150000L,"SUM");
      Atomic(csv,Utf.GetBytes("n,sum,completedUtc\r\n300000,"+sum+","+Utc()+"\r\n"));
      return 0;
    }
    static int RunSolver(){
      bool probe=request.engine=="Probe";
      string path=probe?System.Reflection.Assembly.GetExecutingAssembly().Location:request.program;
      Plain(path);
      CheckOwner();
      int rc;
      var start=new ProcessStartInfo(path,probe?token+" calculate":Options(request,work)){
        WorkingDirectory=work,UseShellExecute=false,CreateNoWindow=true,WindowStyle=ProcessWindowStyle.Hidden,
        RedirectStandardOutput=true,RedirectStandardError=true,RedirectStandardInput=true};
      using(var output=new FileStream(Path.Combine(work,"ld.stdout.log"),FileMode.CreateNew,FileAccess.Write,FileShare.Read,1,true))
      using(var errors=new FileStream(Path.Combine(work,"ld.stderr.log"),FileMode.CreateNew,FileAccess.Write,FileShare.Read,1,true))
      using(var process=new Process{StartInfo=start}) {
        Check(process.Start(),"SOLVER_START");
        child=process.Id;
        try{childTicks=process.StartTime.ToUniversalTime().Ticks;}catch(InvalidOperationException){}
        process.StandardInput.Close();
        var p1=process.StandardOutput.BaseStream.CopyToAsync(output);var p2=process.StandardError.BaseStream.CopyToAsync(errors);
        do {
          try{if(probe) steps=Tail(Path.Combine(work,"ld.stdout.log"),MaxLog).Count(x=>x==10);State("Running",null,null);Logs(false);} catch(IOException){}catch(UnauthorizedAccessException){}
        }while(!process.WaitForExit(probe?5000:30000));
        process.WaitForExit(); rc=process.ExitCode;
        Check(Task.WaitAll(new Task[]{p1,p2},120000),"STREAMS");
      }
      if(probe&&rc==0){
        steps=File.ReadAllLines(Path.Combine(work,"ld.stdout.log")).Length;
        Check(steps==30,"INCOMPLETE_PROBE");
      }
      return rc;
    }

    // The SSH parent must explicitly allow an independent child job (0x0800).
    // Start exactly this application's already checked one-job payload, using the same ordinary token.
    // No token creation, no elevation, no system configuration, and no stdin or terminal handles.
    [StructLayout(LayoutKind.Sequential)]
    struct StartupInfo {
      internal uint cb;
      internal IntPtr reserved, desktop, title;
      internal uint x,y,w,h,cw,ch,fill,flags;
      internal ushort show,cb2;
      internal IntPtr reserved2,stdin,stdout,stderr;
    }
    [StructLayout(LayoutKind.Sequential)]
    struct ProcessInfo { internal IntPtr process, thread; internal uint pid,tid; }
    [DllImport("kernel32.dll",SetLastError=true)]
    static extern bool QueryInformationJobObject(IntPtr job,int tag,[Out] byte[] data,int bytes,out int returned);
    [DllImport("kernel32.dll",SetLastError=true)]
    static extern bool IsProcessInJob(IntPtr process,IntPtr job,out bool member);
    [DllImport("kernel32.dll",CharSet=CharSet.Unicode,SetLastError=true)]
    static extern bool CreateProcessW(string image,StringBuilder args,IntPtr procSec,IntPtr threadSec,bool inherit,uint flags,
      IntPtr env,string cwd,ref StartupInfo si,out ProcessInfo pi);
    [DllImport("kernel32.dll")]
    static extern bool CloseHandle(IntPtr h);
    internal static bool CanSubmit(uint limits){return (limits&0x800)!=0;}
    static int Launch(){
      string me=System.Reflection.Assembly.GetExecutingAssembly().Location;
      CheckCapacity();
      Plain(me);
      Check(IntPtr.Size==8,"X64");
      bool member=false;
      using(var proc=Process.GetCurrentProcess()){
        Check(proc.SessionId==0 && IsProcessInJob(proc.Handle,IntPtr.Zero,out member) && member,"NO_SERVER_JOB");
      }
      byte[] data=new byte[64];int actual=0;
      Check(QueryInformationJobObject(IntPtr.Zero,2,data,data.Length,out actual) && actual==64,"READ_JOB_LIMITS");
      uint limits=BitConverter.ToUInt32(data,16);
      Check(CanSubmit(limits),"INDEPENDENT_EXECUTION_NOT_PERMITTED");
      using(File.Open(Path.Combine(home,"submitted"),FileMode.CreateNew,FileAccess.Write,FileShare.None)){}
      StartupInfo si=new StartupInfo();si.cb=(uint)Marshal.SizeOf(typeof(StartupInfo));
      ProcessInfo pi;
      const uint CREATE_BREAKAWAY_FROM_JOB=0x01000000, CREATE_NO_WINDOW=0x08000000;
      var command=new StringBuilder("\""+me+"\" "+token);
      if(!CreateProcessW(me,command,IntPtr.Zero,IntPtr.Zero,false,CREATE_BREAKAWAY_FROM_JOB|CREATE_NO_WINDOW,IntPtr.Zero,home,ref si,out pi)){
        int error=Marshal.GetLastWin32Error();Console.WriteLine(Json.Serialize(new {pid=0,returned=error,limits=limits}));return 46;
      }
      CloseHandle(pi.thread);CloseHandle(pi.process);
      Console.WriteLine(Json.Serialize(new {pid=pi.pid,returned=0,limits=limits}));
      return 0;
    }

    static int Enter(string[] args){
      home=AppDomain.CurrentDomain.BaseDirectory.TrimEnd('\\');
      id=Path.GetFileName(home);
      bool submit=args.Length==2 && args[1]=="submit";
      bool testChild=args.Length==2 && args[1]=="calculate";
      Check((args.Length==1||submit||testChild) && Is(args[0],"[A-F0-9]{64}"),"STAMP");
      token=args[0];
      Plain(home); string manifest=Path.Combine(home,"request.json");Plain(manifest);
      Check(new FileInfo(manifest).Length<=49152,"MANIFEST");
      var data=File.ReadAllBytes(manifest);
      using(var stream=new MemoryStream(data)) Check(Hash(stream)==token,"MANIFEST_HASH");
      request=Json.Deserialize<Request>(Utf.GetString(data));
      Validate(request,id);
      CheckOwner();
      work=Path.Combine(home,"work"); box=Path.Combine(home,"export");
      if(testChild) {
        CheckIndependent();
        Check(request.engine=="Probe" && File.Exists(Path.Combine(home,"claimed")) &&
          Directory.Exists(work) && Environment.CurrentDirectory==work,"NOT_A_PROBE");
        Plain(work);return MathOnly();
      }
      Check(!File.Exists(Path.Combine(home,"state.json"))&&!Directory.Exists(work)&&!Directory.Exists(box),"REPLAY");
      if(submit)return Launch();
      Check(File.Exists(Path.Combine(home,"submitted")),"NOT_SUBMITTED");
      CheckIndependent();
      using(File.Open(Path.Combine(home,"claimed"),FileMode.CreateNew,FileAccess.Write,FileShare.None)){}
      started=Utc(); using(var own=Process.GetCurrentProcess()){self=own.Id;ticks=own.StartTime.ToUniversalTime().Ticks;}
      stage="Claimed";State("Preparing",null,null);
      Make(work);Make(box);return -1;
    }
    public static int Main(string[] args) {
      try{int sent=Enter(args);if(sent>=0)return sent;}catch(Exception e){
        if(args.Length==2 && args[1]=="submit") Console.Error.WriteLine(e is InvalidDataException && Is(e.Message,@"[A-Z0-9_]+")?e.Message:e.GetType().Name);
        if(started!=null){try{State("SetupError",null,e.GetType().Name);}catch(Exception){}}
        return 31;
      }
      int? status=null;
      try{
        stage="Admission";TakeSlot();CheckCapacity();
        if(request.engine!="Probe"){stage="Extract";Extract();}
        CheckCapacity();
        stage=request.engine;State("Starting",null,null);
        status=RunSolver();
        stage="Collect";State("Collecting",status,null);Collect();
        stage="Finished";State(status!=0?"SolverError":(rejected.Count>0?"ReviewOutputs":"Exited"),status,null);
        return status!=0?32:0;
      }catch(Exception e){
        try{
          string why=e is InvalidDataException && Is(e.Message,@"[A-Z0-9_]+")?e.Message:e.GetType().Name;
          if(stage!="Collect"&&stage!="Finished")Logs(true);
          State("NeedsReview",status,why);
        }catch(Exception){}
        return 33;
      }finally{ReleaseSlot();}
    }
  }
}
