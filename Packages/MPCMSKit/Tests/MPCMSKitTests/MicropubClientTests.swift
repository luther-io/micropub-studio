import Foundation
import Testing
@testable import MPCMSKit

@Suite("Micropub Client")
struct MicropubClientTests {
    private func makeAccount(scopes: [String] = ["create", "update", "delete", "media", "read", "draft"]) -> Account {
        Account(
            siteName: "Garden",
            meURL: URL(string: "https://cms.example.com/sites/garden/")!,
            siteURL: URL(string: "https://garden.example.com")!,
            micropubEndpoint: URL(string: "https://cms.example.com/micropub")!,
            mediaEndpoint: URL(string: "https://cms.example.com/media")!,
            tokenEndpoint: URL(string: "https://cms.example.com/token")!,
            revocationEndpoint: URL(string: "https://cms.example.com/token")!,
            scopes: scopes,
            supportedPostTypes: [.article, .note, .photo, .video, .bookmark, .reply],
            destinations: [MicropubDestination(uid: "https://garden.example.com", name: "Garden")]
        )
    }

    @Test("Decodes q=config with and without video post type")
    func fetchConfig() async throws {
        let session = MockURLProtocol.makeSession { request, _ in
            #expect(request.url?.query == "q=config")
            let json = """
            {
              "media-endpoint": "https://cms.example.com/media",
              "destination": [{"uid": "https://garden.example.com", "name": "Garden"}],
              "post-types": [
                {"type": "article", "name": "Article"},
                {"type": "note", "name": "Note"},
                {"type": "photo", "name": "Photo"},
                {"type": "video", "name": "Video"},
                {"type": "bookmark", "name": "Bookmark"},
                {"type": "reply", "name": "Reply"}
              ],
              "syndicate-to": []
            }
            """
            return (makeHTTPResponse(url: request.url!, headers: ["Content-Type": "application/json"]), Data(json.utf8))
        }

        let client = MicropubClient(session: session)
        let config = try await client.fetchConfig(account: makeAccount(), token: "mp_tok")
        #expect(config.mediaEndpoint?.absoluteString == "https://cms.example.com/media")
        #expect(config.destinations.first?.uid == "https://garden.example.com")
        #expect(config.resolvedPostTypes.contains(.video))
    }

    @Test("Never requests draft status with read-only token")
    func readOnlyTokenListGuard() async throws {
        let session = MockURLProtocol.makeSession { request, _ in
            let query = request.url?.query ?? ""
            #expect(query.contains("post-status=published"))
            #expect(!query.contains("post-status=all"))
            #expect(!query.contains("post-status=draft"))
            let json = #"{"items": [], "paging": {"limit": 20, "offset": 0, "total": 0, "hasMore": false}}"#
            return (makeHTTPResponse(url: request.url!, headers: ["Content-Type": "application/json"]), Data(json.utf8))
        }

        let client = MicropubClient(session: session)
        let readOnlyAccount = makeAccount(scopes: ["read"])
        #expect(readOnlyAccount.isReadOnly)
        #expect(!readOnlyAccount.canReadDrafts)

        let res = try await client.listPosts(account: readOnlyAccount, token: "mp_ro", statusFilter: .all)
        #expect(res.items.isEmpty)
    }

    @Test("Decodes polymorphic content, photo, video, and classifies all 6 post types")
    func decodePolymorphicPosts() throws {
        let json = """
        {
          "items": [
            {
              "type": ["h-entry"],
              "properties": {
                "uid": ["1"],
                "url": ["https://garden.example.com/articles/hello/"],
                "published": ["2026-12-20T10:00:00.000Z"],
                "post-status": ["published"],
                "mp-slug": ["hello"],
                "name": ["Hello World"],
                "content": [{"html": "<p>HTML body</p>"}],
                "category": ["swift", "indieweb"],
                "syndication": ["https://bsky.app/profile/test/post/123"]
              }
            },
            {
              "type": ["h-entry"],
              "properties": {
                "uid": ["2"],
                "url": ["https://garden.example.com/photos/sunset/"],
                "published": ["2026-12-21T10:00:00Z"],
                "post-status": ["draft"],
                "content": ["Golden hour"],
                "photo": [
                  "https://media.example.com/p1.webp",
                  {"value": "https://media.example.com/p2.webp", "alt": "Sunset sky"}
                ]
              }
            },
            {
              "type": ["h-entry"],
              "properties": {
                "uid": ["3"],
                "url": ["https://garden.example.com/videos/clip/"],
                "published": ["2026-12-22T10:00:00Z"],
                "video": [{"value": "https://media.example.com/clip.mp4", "alt": "Ocean waves"}]
              }
            },
            {
              "type": ["h-entry"],
              "properties": {
                "uid": ["4"],
                "url": ["https://garden.example.com/bookmarks/spec/"],
                "published": ["2026-12-23T10:00:00Z"],
                "name": ["Micropub Spec"],
                "bookmark-of": ["https://www.w3.org/TR/micropub/"]
              }
            },
            {
              "type": ["h-entry"],
              "properties": {
                "uid": ["5"],
                "url": ["https://garden.example.com/replies/thanks/"],
                "published": ["2026-12-24T10:00:00Z"],
                "in-reply-to": ["https://friend.example.com/post/1"],
                "content": ["Thanks!"]
              }
            },
            {
              "type": ["h-entry"],
              "properties": {
                "uid": ["6"],
                "url": ["https://garden.example.com/notes/quick/"],
                "published": ["2026-12-25T10:00:00Z"],
                "content": ["Just a quick note"]
              }
            }
          ],
          "paging": {"limit": 20, "offset": 0, "total": 6, "hasMore": false}
        }
        """

        let response = try JSONDecoder().decode(MicropubSourceResponse.self, from: Data(json.utf8))
        #expect(response.items.count == 6)
        #expect(response.items[0].type == .article)
        #expect(response.items[0].contentFormat == .html)
        #expect(response.items[0].content == "<p>HTML body</p>")
        #expect(response.items[0].syndication.first?.absoluteString == "https://bsky.app/profile/test/post/123")

        #expect(response.items[1].type == .photo)
        #expect(response.items[1].status == .draft)
        #expect(response.items[1].photos.count == 2)
        #expect(response.items[1].photos[0].alt == nil)
        #expect(response.items[1].photos[1].alt == "Sunset sky")

        #expect(response.items[2].type == .video)
        #expect(response.items[2].videos.first?.alt == "Ocean waves")
        #expect(response.items[3].type == .bookmark)
        #expect(response.items[4].type == .reply)
        #expect(response.items[5].type == .note)
    }

    @Test("Builds create, minimal update diff, delete, and undelete requests")
    func mutatePostLifecycle() async throws {
        let session = MockURLProtocol.makeSession { request, body in
            let json = try JSONSerialization.jsonObject(with: body) as! [String: Any]
            if let action = json["action"] as? String {
                if action == "update" {
                    let replace = json["replace"] as? [String: Any]
                    let deleted = json["delete"] as? [String]
                    #expect((replace?["name"] as? [String]) == ["Updated Title"])
                    #expect(deleted?.contains("summary") == true)
                    #expect(replace?["mp-slug"] == nil)
                    return (
                        makeHTTPResponse(url: request.url!, statusCode: 200),
                        Data(#"{"url":"https://garden.example.com/articles/hello/"}"#.utf8)
                    )
                }
                if action == "delete" {
                    return (makeHTTPResponse(url: request.url!, statusCode: 200), Data(#"{"deleted":true}"#.utf8))
                }
                if action == "undelete" {
                    return (
                        makeHTTPResponse(url: request.url!, statusCode: 200),
                        Data(#"{"url":"https://garden.example.com/articles/hello/"}"#.utf8)
                    )
                }
            } else {
                let props = json["properties"] as? [String: Any]
                #expect((props?["name"] as? [String]) == ["Hello"])
                #expect((props?["post-status"] as? [String]) == ["draft"])
                return (
                    makeHTTPResponse(
                        url: request.url!,
                        statusCode: 201,
                        headers: ["Location": "https://garden.example.com/articles/hello/"]
                    ),
                    Data(#"{"url":"https://garden.example.com/articles/hello/"}"#.utf8)
                )
            }
            return (makeHTTPResponse(url: request.url!, statusCode: 400), Data())
        }

        let client = MicropubClient(session: session)
        let account = makeAccount()

        let createdURL = try await client.createPost(
            account: account,
            token: "mp_tok",
            draft: PostDraftInput(title: "Hello", summary: "Temp summary", content: "Body", slug: "hello", status: .draft)
        )
        #expect(createdURL.absoluteString == "https://garden.example.com/articles/hello/")

        let original = MicropubPost(
            uid: "1",
            url: createdURL,
            published: Date(),
            status: .draft,
            slug: "hello",
            title: "Hello",
            summary: "Temp summary",
            content: "Body"
        )
        let updatedURL = try await client.updatePost(
            account: account,
            token: "mp_tok",
            url: createdURL,
            original: original,
            updated: PostDraftInput(title: "Updated Title", summary: nil, content: "Body", slug: "ignored-slug", status: .published)
        )
        #expect(updatedURL == createdURL)

        try await client.deletePost(account: account, token: "mp_tok", url: createdURL)
        let restored = try await client.undeletePost(account: account, token: "mp_tok", url: createdURL)
        #expect(restored == createdURL)
    }

    @Test("SecureRedirectPolicy blocks cross-origin and HTTPS-to-HTTP authenticated redirects")
    func redirectPolicyProtectsBearerTokens() {
        let originURL = URL(string: "https://cms.example.com/micropub")!
        var origReq = URLRequest(url: originURL)
        origReq.setValue("Bearer mp_secret", forHTTPHeaderField: "Authorization")

        var sameOriginNext = URLRequest(url: URL(string: "https://cms.example.com/micropub/")!)
        sameOriginNext.setValue("Bearer mp_secret", forHTTPHeaderField: "Authorization")
        #expect(
            SecureRedirectPolicy.sanitizedRedirectRequest(
                originalURL: originURL,
                originalRequest: origReq,
                newRequest: sameOriginNext
            ) != nil
        )

        var crossOriginNext = URLRequest(url: URL(string: "https://attacker.example/steal")!)
        crossOriginNext.setValue("Bearer mp_secret", forHTTPHeaderField: "Authorization")
        #expect(
            SecureRedirectPolicy.sanitizedRedirectRequest(
                originalURL: originURL,
                originalRequest: origReq,
                newRequest: crossOriginNext
            ) == nil
        )

        var downgradeNext = URLRequest(url: URL(string: "http://cms.example.com/micropub")!)
        downgradeNext.setValue("Bearer mp_secret", forHTTPHeaderField: "Authorization")
        #expect(
            SecureRedirectPolicy.sanitizedRedirectRequest(
                originalURL: originURL,
                originalRequest: origReq,
                newRequest: downgradeNext
            ) == nil
        )
    }

    @Test("fetchCategories supports both categories and category keys and deduplicates case-insensitively")
    func fetchCategoriesFormats() async throws {
        let account = Account(
            siteName: "Garden",
            meURL: URL(string: "https://cms.example.com/sites/garden/")!,
            siteURL: URL(string: "https://garden.example.com")!,
            micropubEndpoint: URL(string: "https://cms.example.com/micropub")!,
            tokenEndpoint: URL(string: "https://cms.example.com/token")!,
            scopes: ["read"]
        )

        let sessionPlural = MockURLProtocol.makeSession { request, _ in
            let body = #"{"categories":["Swift","  swift  ","Udaipur","Mumbai",""]}"#
            return (makeHTTPResponse(url: request.url!), Data(body.utf8))
        }
        let pluralResult = try await MicropubClient(session: sessionPlural).fetchCategories(
            account: account,
            token: "mp_tok"
        )
        #expect(pluralResult == ["Swift", "Udaipur", "Mumbai"])

        let sessionSingular = MockURLProtocol.makeSession { request, _ in
            let body = #"{"category":["vacation","Vacation","indieweb"]}"#
            return (makeHTTPResponse(url: request.url!), Data(body.utf8))
        }
        let singularResult = try await MicropubClient(session: sessionSingular).fetchCategories(
            account: account,
            token: "mp_tok"
        )
        #expect(singularResult == ["vacation", "indieweb"])
    }

    @Test("Decodes Micro.blog q=source entries with integer uid arrays and maps Micro.blog create scope")
    func microBlogSourceAndScopes() throws {
        let json = """
        {
          "items": [
            {
              "type": "h-entry",
              "properties": {
                "uid": [12345],
                "name": [""],
                "summary": [""],
                "content": ["Hello from Micro.blog"],
                "published": ["2026-04-26T12:00:00+00:00"],
                "post-status": ["published"],
                "url": ["https://demo.micro.blog/2026/04/26/hello.html"],
                "category": ["Travel"],
                "syndication": []
              }
            }
          ]
        }
        """
        let decoded = try JSONDecoder().decode(MicropubSourceResponse.self, from: Data(json.utf8))
        #expect(decoded.items.count == 1)
        #expect(decoded.items[0].uid == "12345")
        #expect(decoded.items[0].title == nil)
        #expect(decoded.items[0].type == .note)
        #expect(decoded.items[0].tags == ["Travel"])

        let microBlogAccount = Account(
            siteName: "demo.micro.blog",
            meURL: URL(string: "https://demo.micro.blog/")!,
            siteURL: URL(string: "https://demo.micro.blog/")!,
            micropubEndpoint: IndieAuthClient.MicroBlogEndpoints.micropubEndpoint,
            mediaEndpoint: IndieAuthClient.MicroBlogEndpoints.mediaEndpoint,
            tokenEndpoint: IndieAuthClient.MicroBlogEndpoints.tokenEndpoint,
            scopes: ["create"]
        )
        #expect(microBlogAccount.isMicroBlog)
        #expect(microBlogAccount.canCreate)
        #expect(microBlogAccount.canUpdate)
        #expect(microBlogAccount.canDelete)
        #expect(microBlogAccount.canUploadMedia)

        let readOnlyAccount = Account(
            siteName: "Read Only",
            meURL: URL(string: "https://example.com/")!,
            siteURL: URL(string: "https://example.com/")!,
            micropubEndpoint: URL(string: "https://example.com/micropub")!,
            tokenEndpoint: URL(string: "https://example.com/token")!,
            scopes: ["read"]
        )
        #expect(!readOnlyAccount.isMicroBlog)
        #expect(!readOnlyAccount.canUpdate)
        #expect(!readOnlyAccount.canDelete)
    }

    @Test("Builds minimal update payloads for inline caption and photo alt-text edits")
    func inlineCaptionAndPhotoAltMinimalDiff() throws {
        let postURL = URL(string: "https://blog.example.com/photos/test")!
        let photoURL = URL(string: "https://blog.example.com/media/shot1.webp")!
        let original = MicropubPost(
            uid: "p1",
            url: postURL,
            published: Date(timeIntervalSince1970: 1_700_000_000),
            status: .published,
            content: "Original caption",
            photos: [MediaReference(value: photoURL, alt: "Old alt")]
        )

        let altUpdatedInput = PostDraftInput(
            content: original.content,
            status: original.status,
            publishedAt: original.published,
            photos: [MediaReference(value: photoURL, alt: "Fuji Velvia 50")]
        )
        let altData = try altUpdatedInput.buildUpdatePayload(url: postURL, original: original)
        let altJSON = try JSONSerialization.jsonObject(with: altData) as! [String: Any]
        let altReplace = altJSON["replace"] as? [String: Any]
        #expect(altReplace?.keys.sorted() == ["photo"])
        #expect(altJSON["delete"] == nil)

        let captionUpdatedInput = PostDraftInput(
            content: "New caption",
            status: original.status,
            publishedAt: original.published,
            photos: original.photos
        )
        let captionData = try captionUpdatedInput.buildUpdatePayload(url: postURL, original: original)
        let captionJSON = try JSONSerialization.jsonObject(with: captionData) as! [String: Any]
        let captionReplace = captionJSON["replace"] as? [String: Any]
        #expect(captionReplace?.keys.sorted() == ["content"])
        #expect((captionReplace?["content"] as? [String]) == ["New caption"])
    }
}
