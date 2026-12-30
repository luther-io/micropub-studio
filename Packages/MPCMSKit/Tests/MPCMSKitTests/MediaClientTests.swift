import Foundation
import Testing
@testable import MPCMSKit

@Suite("Media Client")
struct MediaClientTests {
    private func makeAccount() -> Account {
        Account(
            siteName: "Garden",
            meURL: URL(string: "https://cms.example.com/sites/garden/")!,
            siteURL: URL(string: "https://garden.example.com")!,
            micropubEndpoint: URL(string: "https://cms.example.com/micropub")!,
            mediaEndpoint: URL(string: "https://cms.example.com/media")!,
            tokenEndpoint: URL(string: "https://cms.example.com/token")!,
            scopes: ["create", "media", "read"],
            destinations: [MicropubDestination(uid: "https://garden.example.com", name: "Garden")]
        )
    }

    @Test("Decodes GET /media?q=source including EXIF, location, rights, variants, and video status")
    func listMedia() async throws {
        let session = MockURLProtocol.makeSession { request, _ in
            #expect(request.url?.query?.contains("q=source") == true)
            let json = """
            {
              "items": [
                {
                  "url": "https://media.example.com/s1/2026/11/abc-sunset-w960.webp",
                  "published": "2026-11-29T12:00:00.000Z",
                  "name": "sunset.jpg",
                  "content-type": "image/webp",
                  "size": 84210,
                  "width": 3024,
                  "height": 4032,
                  "variants": {
                    "480": {"url": "https://media.example.com/s1/2026/11/abc-sunset-w480.webp", "width": 480, "height": 640},
                    "960": {"url": "https://media.example.com/s1/2026/11/abc-sunset-w960.webp", "width": 960, "height": 1280}
                  },
                  "exif": {
                    "make": "FUJIFILM",
                    "model": "X-T5",
                    "lens": "XF35mmF2 R WR",
                    "focalLengthMm": 35,
                    "aperture": 2.8,
                    "shutterSpeed": "1/250",
                    "iso": 400
                  },
                  "location": {
                    "city": "Bengaluru",
                    "region": "Karnataka",
                    "country": "India",
                    "countryCode": "IN",
                    "attribution": "© OpenStreetMap contributors"
                  },
                  "rights": {
                    "creator": "NASA",
                    "copyrightNotice": null,
                    "licenseUrl": "https://www.nasa.gov/nasa-brand-center/images-and-media/",
                    "sourceUrl": "https://images.nasa.gov/"
                  }
                },
                {
                  "url": "https://media.example.com/s1/2026/12/def-clip.mp4",
                  "published": "2026-12-01T08:00:00.000Z",
                  "name": "clip.mov",
                  "content-type": "video/mp4",
                  "size": 5242880,
                  "width": 1080,
                  "height": 1920,
                  "variants": {
                    "480": {"url": "https://media.example.com/s1/2026/12/def-clip-w480.webp", "width": 480, "height": 853}
                  },
                  "status": "processing",
                  "duration": 14.2
                }
              ],
              "paging": {"limit": 24, "offset": 0, "total": 2, "hasMore": false}
            }
            """
            return (makeHTTPResponse(url: request.url!, headers: ["Content-Type": "application/json"]), Data(json.utf8))
        }

        let client = MediaClient(session: session)
        let response = try await client.listMedia(account: makeAccount(), token: "mp_tok")
        #expect(response.items.count == 2)

        let photo = response.items[0]
        #expect(!photo.isVideo)
        #expect(photo.thumbnailURL?.absoluteString == "https://media.example.com/s1/2026/11/abc-sunset-w480.webp")
        #expect(photo.exif?.cameraDescription == "FUJIFILM X-T5")
        #expect(photo.location?.displayName == "Bengaluru, Karnataka, India")
        #expect(photo.location?.attributionText == "© OpenStreetMap contributors")
        #expect(photo.rights?.creator == "NASA")

        let video = response.items[1]
        #expect(video.isVideo)
        #expect(video.status == .processing)
        #expect(video.formattedDuration == "0:14")
        #expect(video.thumbnailURL?.absoluteString == "https://media.example.com/s1/2026/12/def-clip-w480.webp")
    }

    @Test("Streams multipart upload to POST /media with mp-destination and returns Location")
    func uploadMediaMultipart() async throws {
        let tempInput = FileManager.default.temporaryDirectory
            .appendingPathComponent("mpcms-test-upload-\(UUID().uuidString).jpg")
        let sampleBytes = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0x00, 0x01])
        try sampleBytes.write(to: tempInput)
        defer { try? FileManager.default.removeItem(at: tempInput) }

        let session = MockURLProtocol.makeSession { request, body in
            let ct = request.value(forHTTPHeaderField: "Content-Type") ?? ""
            #expect(ct.hasPrefix("multipart/form-data; boundary="))
            let bodyText = String(data: body, encoding: .isoLatin1) ?? ""
            #expect(bodyText.contains(#"name="mp-destination""#))
            #expect(bodyText.contains("https://garden.example.com"))
            #expect(bodyText.contains(#"name="file"; filename="sunset.jpg""#))
            #expect(bodyText.contains("Content-Type: image/jpeg"))
            #expect(body.range(of: sampleBytes) != nil)

            return (
                makeHTTPResponse(
                    url: request.url!,
                    statusCode: 201,
                    headers: ["Location": "https://media.example.com/s1/2026/12/abc-sunset-w960.webp"]
                ),
                Data(#"{"url":"https://media.example.com/s1/2026/12/abc-sunset-w960.webp"}"#.utf8)
            )
        }

        let client = MediaClient(session: session)
        let uploadedURL = try await client.uploadMedia(
            account: makeAccount(),
            token: "mp_tok",
            fileURL: tempInput,
            filename: "sunset.jpg",
            contentType: "image/jpeg"
        )
        #expect(uploadedURL.absoluteString == "https://media.example.com/s1/2026/12/abc-sunset-w960.webp")
    }

    @Test("MediaAsset.matchingPosts matches direct photo, variant, video, and inline content URLs")
    func mediaAssetMatchesAssociatedPosts() {
        let originalURL = URL(string: "https://media.example.com/s1/2026/12/palace.jpg")!
        let variantURL = URL(string: "https://media.example.com/s1/2026/12/palace-w960.webp")!
        let videoURL = URL(string: "https://media.example.com/s1/2026/12/clip.mp4")!

        let photoAsset = MediaAsset(
            url: originalURL,
            published: Date(),
            name: "palace.jpg",
            contentType: "image/jpeg",
            size: 123_456,
            variants: ["960": MediaVariant(url: variantURL, width: 960, height: 640)]
        )
        let videoAsset = MediaAsset(
            url: videoURL,
            published: Date(),
            name: "clip.mp4",
            contentType: "video/mp4",
            size: 5_000_000,
            status: .ready
        )

        let directPhotoPost = MicropubPost(
            uid: "p1",
            url: URL(string: "https://garden.example.com/p1")!,
            published: Date(),
            title: "Direct Photo",
            photos: [MediaReference(value: originalURL)]
        )
        let variantPhotoPost = MicropubPost(
            uid: "p2",
            url: URL(string: "https://garden.example.com/p2")!,
            published: Date(),
            title: "Variant Photo",
            photos: [MediaReference(value: variantURL)]
        )
        let inlineContentPost = MicropubPost(
            uid: "p3",
            url: URL(string: "https://garden.example.com/p3")!,
            published: Date(),
            title: "Inline Article",
            content: "Look at ![Palace](https://media.example.com/s1/2026/12/palace-w960.webp)"
        )
        let videoPost = MicropubPost(
            uid: "p4",
            url: URL(string: "https://garden.example.com/p4")!,
            published: Date(),
            title: "Clip",
            videos: [MediaReference(value: videoURL)]
        )
        let unrelatedPost = MicropubPost(
            uid: "p5",
            url: URL(string: "https://garden.example.com/p5")!,
            published: Date(),
            title: "Unrelated",
            content: "Just text"
        )

        let allPosts = [directPhotoPost, variantPhotoPost, inlineContentPost, videoPost, unrelatedPost]
        #expect(photoAsset.matchingPosts(in: allPosts).map(\.uid) == ["p1", "p2", "p3"])
        #expect(videoAsset.matchingPosts(in: allPosts).map(\.uid) == ["p4"])
    }

    @Test("Decodes Micro.blog media q=source response without paging or content-type")
    func decodesMicroBlogMediaWithoutPaging() throws {
        let json = """
        {
          "items": [
            {
              "url": "https://demo.micro.blog/uploads/2026/photo.png",
              "published": "2026-06-06T14:14:09+00:00"
            },
            {
              "url": "https://demo.micro.blog/uploads/2026/clip.mp4",
              "published": "2026-06-01T11:05:30+00:00"
            }
          ]
        }
        """
        let decoded = try JSONDecoder().decode(MediaSourceResponse.self, from: Data(json.utf8))
        #expect(decoded.paging == nil)
        #expect(decoded.items.count == 2)
        #expect(decoded.items[0].contentType == "image/png")
        #expect(!decoded.items[0].isVideo)
        #expect(decoded.items[1].contentType == "video/mp4")
        #expect(decoded.items[1].isVideo)
    }
}
