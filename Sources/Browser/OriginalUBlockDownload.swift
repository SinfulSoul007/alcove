import Foundation
import BrowserCore

/// Cookie-free transfer of one fixed official release. GitHub's asset redirect
/// is allowed, with the exact archive length and SHA-256 checked before staging.
final class OriginalUBlockDownload:NSObject,URLSessionDataDelegate,@unchecked Sendable {
    private let lock=NSLock()
    private var continuation:CheckedContinuation<Data,Error>?,session:URLSession?,task:URLSessionDataTask?
    private var bytes=Data(),started=false,completed=false,cancelled=false,accepted=false,redirects=0
    static func fetch()async throws->Data {
        let transfer=OriginalUBlockDownload()
        let bytes=try await withTaskCancellationHandler(operation:{try await withCheckedThrowingContinuation{transfer.start($0)}},onCancel:{transfer.cancel()})
        try Task.checkCancellation();return bytes
    }
    private func request(_ url:URL)->URLRequest {
        var request=URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:20)
        request.httpShouldHandleCookies=false;request.setValue("identity",forHTTPHeaderField:"Accept-Encoding")
        return request
    }
    private func start(_ continuation:CheckedContinuation<Data,Error>){
        lock.lock();guard !started else{lock.unlock();continuation.resume(throwing:CancellationError());return}
        started=true;self.continuation=continuation
        guard !cancelled else{lock.unlock();finish(.failure(CancellationError()));return}
        let configuration=URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies=false;configuration.httpCookieStorage=nil;configuration.urlCredentialStorage=nil;configuration.urlCache=nil
        configuration.timeoutIntervalForResource=60;configuration.timeoutIntervalForRequest=20
        let queue=OperationQueue();queue.maxConcurrentOperationCount=1
        let session=URLSession(configuration:configuration,delegate:self,delegateQueue:queue),task=session.dataTask(with:request(EngineOriginalUBlockRelease.url))
        self.session=session;self.task=task;lock.unlock();task.resume()
    }
    private func cancel(){lock.lock();cancelled=true;let active=started;lock.unlock();if active{finish(.failure(CancellationError()))}}
    private func finish(_ result:Result<Data,Error>){
        lock.lock();guard !completed,let continuation else{lock.unlock();return};completed=true;self.continuation=nil
        let session=self.session,task=self.task;self.session=nil;self.task=nil;bytes=Data();lock.unlock()
        task?.cancel();session?.invalidateAndCancel();continuation.resume(with:result)
    }
    private func invalid()->Error {ExtensionValidationError.invalidArchive("The original uBlock Origin download was incomplete or came from an unexpected address.")}
    func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,newRequest request:URLRequest,completionHandler:@escaping(URLRequest?)->Void){
        lock.lock();redirects+=1;let allowed = !completed && redirects<=3 && request.url.map(EngineOriginalUBlockRelease.allowsDownload)==true;lock.unlock()
        guard allowed,let url=request.url else{completionHandler(nil);finish(.failure(invalid()));return};completionHandler(self.request(url))
    }
    func urlSession(_ session:URLSession,didReceive challenge:URLAuthenticationChallenge)async->(URLSession.AuthChallengeDisposition,URLCredential?){
        (challenge.protectionSpace.authenticationMethod==NSURLAuthenticationMethodServerTrust ? .performDefaultHandling:.cancelAuthenticationChallenge,nil)
    }
    func urlSession(_ session:URLSession,task:URLSessionTask,didReceive challenge:URLAuthenticationChallenge)async->(URLSession.AuthChallengeDisposition,URLCredential?){
        (challenge.protectionSpace.authenticationMethod==NSURLAuthenticationMethodServerTrust ? .performDefaultHandling:.cancelAuthenticationChallenge,nil)
    }
    func urlSession(_ session:URLSession,dataTask:URLSessionDataTask,didReceive response:URLResponse,completionHandler:@escaping(URLSession.ResponseDisposition)->Void){
        guard let http=response as? HTTPURLResponse,let url=http.url,EngineOriginalUBlockRelease.allowsDownload(url),http.statusCode==200,
              ["application/zip","application/octet-stream","application/x-zip-compressed"].contains(http.mimeType?.lowercased() ?? ""),
              http.expectedContentLength < 0 || http.expectedContentLength==Int64(EngineOriginalUBlockRelease.archiveBytes),
              http.value(forHTTPHeaderField:"Content-Encoding").map({$0.lowercased()=="identity"}) ?? true else{
            completionHandler(.cancel);finish(.failure(invalid()));return
        }
        lock.lock();let active = !completed;if active{accepted=true};lock.unlock();completionHandler(active ? .allow:.cancel)
    }
    func urlSession(_ session:URLSession,dataTask:URLSessionDataTask,didReceive data:Data){
        lock.lock();guard !completed,accepted else{lock.unlock();return}
        guard data.count<=EngineOriginalUBlockRelease.archiveBytes-bytes.count else{lock.unlock();finish(.failure(invalid()));return}
        bytes.append(data);lock.unlock()
    }
    func urlSession(_ session:URLSession,task:URLSessionTask,didCompleteWithError error:Error?){
        lock.lock();let data=bytes,valid=accepted && bytes.count==EngineOriginalUBlockRelease.archiveBytes;lock.unlock()
        if let error{finish(.failure(error))}else{finish(valid ? .success(data):.failure(invalid()))}
    }
}
