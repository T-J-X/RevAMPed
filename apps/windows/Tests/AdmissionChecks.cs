using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using RevAMPed;

// C11b. Exercise the same public adapter sequence the desktop uses. The
// transport changes only synthesized JSON. No request can reach a socket.
internal static class AdmissionChecks
{
    private static readonly int ExpectedSize = Vault.DiagnosticTone(330, 7500).Length;
    private sealed class Response(SyntheticPlex gateway, bool decision, int? catalogVersion = null,
        int? freshVersion = null) : DelegatingHandler(gateway)
    {
        internal Action<JsonObject[]>? Mutate;
        internal Action<JsonObject[]>? CatalogMutation;

        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken ct)
        {
            var reply = await base.SendAsync(request, ct);
            var path = request.RequestUri!.AbsolutePath;
            bool sections = path == "/library/sections";
            const string decisionPath = "/music/:/transcode/universal/decision";
            const string metadataPath = "/library/metadata/14";
            if (path == decisionPath)
            {
                var query = request.RequestUri.Query.TrimStart('?').Split('&');
                foreach (string field in new[] { "mediaIndex=", "partIndex=" })
                    Require(query.Single(x => x.StartsWith(field, StringComparison.Ordinal)) == field + "0");
            }
            int? version = path switch
            {
                "/library/sections/9/all" => catalogVersion,
                metadataPath => freshVersion,
                _ => null
            };
            var mutation = path == "/library/sections/9/all" ? CatalogMutation :
                path == (decision ? decisionPath : metadataPath) ? Mutate : null;
            if (!sections && version == null && mutation == null) return reply;
            var json = JsonNode.Parse(await reply.Content.ReadAsStringAsync(ct))!;
            var box = json["MediaContainer"]!.AsObject();
            if (sections) box["Directory"]![0]!["uuid"] = "section-fixture";
            else
            {
                var track = box["Metadata"]![0]!.AsObject();
                var media = track["Media"]![0]!.AsObject();
                var part = media["Part"]![0]!.AsObject();
                if (version != null && track["ratingKey"]?.ToString() == "14") media["id"] = version.Value;
                mutation?.Invoke([box, track, media, part]);
            }
            reply.Content.Dispose();
            reply.Content = new StringContent(json.ToJsonString(), Encoding.UTF8, "application/json");
            return reply;
        }
    }

    private static void Require(bool value)
    {
        if (!value) throw new InvalidOperationException();
    }

    private static async Task Exercise(bool decision, bool renewal, Action<JsonObject[]> mutate, bool allowed = false,
        PlexFault? expectedFault = null, int? catalogVersion = null, int? freshVersion = null)
    {
        var store = new ScratchSecrets();
        var clock = new TrialClock();
        var gateway = new SyntheticPlex(store, clock);
        var transport = new Response(gateway, decision, catalogVersion, freshVersion);
        using var session = new PlexSession(store, transport, clock, clock.Pause);
        var id = (await gateway.Load(session)).Tracks.First().Id;
        var target = new byte[128];
        using var stream = renewal ? await session.OpenStream(id, default) : null;
        if (stream != null)
        {
            await stream.ReadExactlyAsync(new byte[32]);
            Require(gateway.Ranges == 1);
            clock.Advance(TimeSpan.FromMinutes(2));
        }
        transport.Mutate = mutate;
        try
        {
            using var reader = stream ?? await session.OpenStream(id, default);
            await reader.ReadExactlyAsync(target);
            Require(allowed && target.SequenceEqual(gateway.Sound.Skip(renewal ? 32 : 0).Take(target.Length)));
            Require(reader.CanDispatch && gateway.Decisions == (renewal ? 2 : 1) && gateway.Ranges == gateway.Decisions);
            return;
        }
        catch (PlexException error) when (!allowed && !renewal)
        {
            Require(expectedFault == null || error.Fault == expectedFault);
        }
        catch (IOException) when (!allowed && renewal && stream is { CanRead: false, Failure: not null })
        {
            Require(expectedFault == null || stream.Failure.Fault == expectedFault);
        }
        Require(target.All(b => b == 0) && gateway.Ranges == (renewal ? 1 : 0));
        Require(gateway.Decisions == (renewal ? 1 : 0) + (decision ? 1 : 0));
    }

    // Keep a valid matching direct-play part in every reply. Only the
    // decision codes vary. A missing property is distinct from JSON null.
    private static async Task DecisionCodes(Func<string, Func<Task>, Task> test, bool renewal)
    {
        var prefix = "review.W18." + (renewal ? "renew." : "open.");
        Task Probe(string? general, string? direct, bool allowed = false) =>
            Exercise(true, renewal, rows =>
            {
                if (general == null) rows[0].Remove("generalDecisionCode");
                else rows[0]["generalDecisionCode"] = JsonNode.Parse(general);
                if (direct != null) rows[0]["directPlayDecisionCode"] = JsonNode.Parse(direct);
            }, allowed, PlexFault.Unsupported);

        foreach (var code in new[] { "1000", "\"1000\"" })
        {
            string kind = code == "1000" ? "integer" : "text";
            await test(prefix + kind + "-optional-omitted", () => Probe(code, null, true));
            await test(prefix + kind + "-direct-integer", () => Probe(code, "1000", true));
            await test(prefix + kind + "-direct-text", () => Probe(code, "\"1000\"", true));
        }
        await test(prefix + "missing-general", () => Probe(null, "1000"));
        await test(prefix + "both-omitted", () => Probe(null, null));
        await test(prefix + "conversion-only", () => Probe("1001", null));
        foreach (var (name, value) in new (string, string)[]
        {
            ("conversion", "1001"), ("unknown", "1999"), ("refused", "3000"), ("refused-text", "\"3000\""),
            ("null", "null"), ("boolean", "true"), ("fraction", "1000.5"), ("exponent", "1e3"),
            ("exponent-text", "\"1e3\""), ("leading-zero", "\"01000\""), ("space", "\"1000 \""),
            ("empty", "\"\""), ("object", "{}"), ("array", "[1000]")
        })
        {
            await test(prefix + "general-" + name, () => Probe(value, "1000"));
            await test(prefix + "direct-" + name, () => Probe("1000", value));
        }
    }

    private static async Task SelectionEvidence(Func<string, Func<Task>, Task> test, bool renewal)
    {
        var prefix = "review.W19." + (renewal ? "renew." : "open.");
        Task Version(string name, Action<JsonObject[]> change, bool allowed = false, int? catalog = 301,
            int? fresh = 301) => test(prefix + name, () => Exercise(true, renewal, change, allowed,
                PlexFault.Unsupported, catalog, fresh));
        await Version("version-omitted", _ => { }, true);
        await Version("version-all-omitted", _ => { }, true, null, null);
        await Version("version-fresh-only", rows => rows[2]["id"] = 301, true, null);
        await Version("version-replaced", rows => rows[2]["id"] = 302);
        await Version("version-uncorroborated", rows => rows[2]["id"] = 301, false, null, null);
        await Version("version-mixed-types", rows =>
        {
            rows[1]["index"] = 8; // Album track number, unrelated to the selection.
            rows[1]["type"] = "track";
            rows[1]["key"] = "/library/metadata/14";
            rows[2]["id"] = "301";
            foreach (var row in rows)
            {
                row["ratingKey"] = 14;
                row["librarySectionID"] = 9;
                row["mediaIndex"] = 0;
                row["partIndex"] = "0";
                row["decision"] = "directplay";
                row["size"] = row == rows[0] ? "1" : ExpectedSize.ToString();
            }
        }, true);
        await test(prefix + "version-metadata-multiple", () => Exercise(false, renewal, rows =>
        {
            rows[2]["id"] = "301";
            var alternate = rows[2].DeepClone();
            alternate["id"] = 302;
            rows[1]["Media"]!.AsArray().Add(alternate);
        }, true, catalogVersion: 301, freshVersion: 301));
        foreach (int? catalog in new int?[] { 301, null })
        {
            if (catalog == null && !renewal) continue;
            string origin = catalog == null ? "first-read" : "catalog";
            await test(prefix + origin + "-version-changed", () => Exercise(false, renewal,
                rows => rows[2]["id"] = 302, false, PlexFault.CatalogueChanged, catalog, 301));
            await test(prefix + origin + "-version-lost", () => Exercise(false, renewal,
                rows => rows[2].Remove("id"), false, PlexFault.CatalogueChanged, catalog, 301));
        }
        foreach (bool decision in new[] { true, false })
        {
            string group = prefix + (decision ? "decision." : "metadata.");
            foreach (string field in new[] { "mediaIndex", "partIndex" })
            {
                await test(group + field + "-zero", () => Exercise(decision, renewal, rows =>
                {
                    rows[0][field] = "0";
                    rows[1][field] = 0;
                    rows[2][field] = "0";
                    rows[3][field] = 0;
                }, true));
                await test(group + field + "-conflict", async () =>
                {
                    for (int depth = 0; depth < 4; depth++)
                        await Exercise(decision, renewal, rows => rows[depth][field] = 1,
                            expectedFault: PlexFault.Unsupported);
                });
                await test(group + field + "-malformed", async () =>
                {
                    foreach (string invalid in new[] { "null", "true", "0.0", "-0", "0e0", "\"00\"", "\" 0\"", "[]" })
                        await Exercise(decision, renewal, rows => rows[2][field] = JsonNode.Parse(invalid),
                            expectedFault: PlexFault.Unsupported);
                });
            }
            await test(group + "malformed-version", async () =>
            {
                foreach (string invalid in new[] { "null", "false", "301.5", "\"0301\"", "\" \"", "{}" })
                    await Exercise(decision, renewal, rows => rows[2]["id"] = JsonNode.Parse(invalid),
                        catalogVersion: 301, freshVersion: 301);
            });
            await test(group + "malformed-source", async () =>
            {
                foreach (string field in new[] { "ratingKey", "librarySectionID", "machineIdentifier", "exists", "accessible" })
                    await Exercise(decision, renewal, rows => rows[2][field] = null);
                await Exercise(decision, renewal, rows => rows[1]["key"] = " ");
                await Exercise(decision, renewal, rows => rows[1]["key"] = "/library/metadata/15");
            });
            await test(group + "malformed-count-or-length", async () =>
            {
                for (int depth = 0; depth < 4; depth++)
                {
                    await Exercise(decision, renewal, rows => rows[depth]["size"] = null);
                    await Exercise(decision, renewal, rows => rows[depth]["size"] = depth == 0 ? "01" : "0" + ExpectedSize);
                }
            });
        }
        foreach (var (depth, field) in new[] { (0, "Metadata"), (1, "Media"), (2, "Part") })
            await Version("duplicate-" + field, rows =>
            {
                var list = rows[depth][field]!.AsArray();
                list.Add(list[0]!.DeepClone());
            });
        await Version("part-key-mismatch", rows => rows[3]["key"] = "/library/parts/17/9999/file.wav");
        await Version("part-key-null", rows => rows[3]["key"] = null);
        await Version("part-verdict-missing", rows => rows[3].Remove("decision"));
        await Version("track-type-null", rows => rows[1]["type"] = null);
        foreach (var (depth, node) in new[] { (0, "container"), (1, "track"), (2, "media"), (3, "part") })
        {
            await Version(node + "-conflict", rows => rows[depth]["decision"] = "transcode");
            await Version(node + "-null", rows => rows[depth]["decision"] = null);
            await Version(node + "-blank", rows => rows[depth]["decision"] = " ");
        }
    }

    private static async Task FreshDecisions(Func<string, Func<Task>, Task> test, bool renewal)
    {
        var prefix = "review.W20." + (renewal ? "renew." : "open.");
        foreach (var (depth, node) in new[] { (0, "container"), (1, "track"), (2, "media"), (3, "part") })
        {
            Task Probe(string name, Action<JsonObject[]> change, bool allowed = false) => test(
                prefix + node + "-" + name, () => Exercise(false, renewal, change, allowed, PlexFault.Unsupported));
            Task Refuse(string name, JsonNode? value) => Probe(name, rows =>
            {
                // Matching verdicts elsewhere cannot override a conflict.
                foreach (var row in rows) row["decision"] = "directplay";
                rows[depth]["decision"] = value;
            });
            await Probe("matching", rows => rows[depth]["decision"] = "directplay", true);
            await Probe("omitted", rows =>
            {
                foreach (var row in rows) row["decision"] = "directplay";
                rows[depth].Remove("decision");
            }, true);
            await Refuse("conversion", "transcode");
            await Refuse("remux", "directstream");
            await Refuse("null", null);
            await Refuse("boolean", true);
            await Refuse("padded", "directplay ");
        }
        await test(prefix + "other-version", () => Exercise(false, renewal, rows =>
        {
            rows[1]["index"] = 9;
            rows[1]["parentIndex"] = 2;
            var alternate = rows[2].DeepClone();
            alternate["id"] = 302;
            alternate["decision"] = "transcode";
            rows[1]["Media"]!.AsArray().Add(alternate);
        }, true, catalogVersion: 301, freshVersion: 301));
    }

    private static async Task ResumeVersion(int? before, int? after)
    {
        var store = new ScratchSecrets();
        var device = Library.Empty(Library.Device);
        async Task<ConnectedLibrary> Load(int? version, bool signIn)
        {
            var clock = new TrialClock();
            var gateway = new SyntheticPlex(store, clock);
            var transport = new Response(gateway, true, version);
            using var session = new PlexSession(store, transport, clock, clock.Pause);
            var catalog = await gateway.Load(session, signIn);
            if (version == null)
            {
                // Pin the versionless identity used by earlier installations.
                var legacy = new { recording = catalog.Tracks[0].Id, ID = "17", Path = gateway.PartKey, Size = ExpectedSize };
                Require(catalog.Tracks[0].Rendition == Convert.ToHexStringLower(
                    SHA256.HashData(JsonSerializer.SerializeToUtf8Bytes(legacy))));
            }
            return new ConnectedLibrary(store, device, catalog);
        }
        var branch = await Load(before, true);
        var id = branch.View.Tracks[0].Id;
        var queue = new ListeningQueue().Enqueue([id, id], Placement.Now) with
            { PositionMs = 1800, ResumeFingerprint = new string('a', 64) };
        branch.Commit(branch.View with { Queue = queue, Favourites = [id] }, _ => throw new InvalidOperationException());
        var restored = (await Load(after, false)).View;
        Require(restored.Favourites.SequenceEqual([id]) && restored.Queue.Entries.SequenceEqual(queue.Entries) &&
            restored.Queue.CurrentID == queue.CurrentID && restored.Queue.PositionMs == (before == after ? 1800 : 0) &&
            restored.Queue.ResumeFingerprint == (before == after ? queue.ResumeFingerprint : null));
    }

    internal static async Task Run(Func<string, Func<Task>, Task> test)
    {
        await DecisionCodes(test, renewal: false);
        await DecisionCodes(test, renewal: true);
        await SelectionEvidence(test, renewal: false);
        await SelectionEvidence(test, renewal: true);
        await FreshDecisions(test, renewal: false);
        await FreshDecisions(test, renewal: true);
        await test("review.W20.retry.corrected-fresh-answer", async () =>
        {
            var store = new ScratchSecrets();
            var clock = new TrialClock();
            var gateway = new SyntheticPlex(store, clock);
            var transport = new Response(gateway, false)
            {
                // Browsing never authorizes playback. A fresh lookup still decides.
                CatalogMutation = rows => rows[2]["decision"] = "transcode",
                Mutate = rows => rows[3]["decision"] = "transcode"
            };
            using var session = new PlexSession(store, transport, clock, clock.Pause);
            var id = (await gateway.Load(session)).Tracks[0].Id;
            try
            {
                using var refused = await session.OpenStream(id, default);
                throw new InvalidOperationException();
            }
            catch (PlexException error) when (error.Fault == PlexFault.Unsupported) { }
            Require(gateway.Decisions == 0 && gateway.Ranges == 0);
            transport.Mutate = rows => rows[3]["decision"] = "directplay";
            using var retry = await session.OpenStream(id, default);
            var bytes = new byte[128];
            await retry.ReadExactlyAsync(bytes);
            Require(retry.CanDispatch && gateway.Decisions == 1 && gateway.Ranges == 1 &&
                bytes.SequenceEqual(gateway.Sound.Take(bytes.Length)));
        });
        await test("review.W19.resume.versionless", () => ResumeVersion(null, null));
        await test("review.W19.resume.same-version", () => ResumeVersion(301, 301));
        await test("review.W19.resume.changed-version", () => ResumeVersion(301, 302));
        await test("review.W19.resume.newly-versioned", () => ResumeVersion(null, 301));
        await test("review.W19.resume.version-lost", () => ResumeVersion(301, null));
        await test("review.W19.retry.corrected-version", async () =>
        {
            var store = new ScratchSecrets();
            var clock = new TrialClock();
            var gateway = new SyntheticPlex(store, clock);
            var transport = new Response(gateway, true, 301, 301) { Mutate = rows => rows[2]["id"] = 302 };
            using var session = new PlexSession(store, transport, clock, clock.Pause);
            var id = (await gateway.Load(session)).Tracks[0].Id;
            try
            {
                using var refused = await session.OpenStream(id, default);
                throw new InvalidOperationException();
            }
            catch (PlexException error) when (error.Fault == PlexFault.Unsupported) { }
            Require(gateway.Decisions == 1 && gateway.Ranges == 0);
            transport.Mutate = rows => rows[2]["id"] = "301";
            using var retry = await session.OpenStream(id, default);
            var bytes = new byte[128];
            await retry.ReadExactlyAsync(bytes);
            Require(retry.CanDispatch && gateway.Decisions == 2 && gateway.Ranges == 1 &&
                bytes.SequenceEqual(gateway.Sound.Take(bytes.Length)));
        });
        foreach (bool decision in new[] { false, true })
        foreach (bool renewal in new[] { false, true })
        {
            var prefix = "review.W11." + (decision ? "decision" : "metadata") + (renewal ? "-renew." : "-open.");
            await test(prefix + "same-part-size-and-count", async () =>
            {
                await Exercise(decision, renewal, rows => rows[0]["size"] = 2);
                foreach (int depth in new[] { 1, 2, 3 })
                    await Exercise(decision, renewal, rows => rows[depth]["size"] = ExpectedSize + 1);
            });
            await test(prefix + "accessible-and-exists", async () =>
            {
                foreach (int depth in Enumerable.Range(0, 4))
                {
                    await Exercise(decision, renewal, rows => rows[depth]["accessible"] = false);
                    await Exercise(decision, renewal, rows => rows[depth]["exists"] = "0");
                }
            });
            await test(prefix + "section-server-and-recording", async () =>
            {
                foreach (int depth in Enumerable.Range(0, 4))
                {
                    await Exercise(decision, renewal, rows => rows[depth]["librarySectionID"] = 10);
                    await Exercise(decision, renewal, rows => rows[depth]["librarySectionUUID"] = "unrelated");
                    await Exercise(decision, renewal, rows => rows[depth]["machineIdentifier"] = "different");
                    await Exercise(decision, renewal, rows => rows[depth]["ratingKey"] = 15);
                }
            });
            await test(prefix + "matching-facts-and-container-count", () =>
                Exercise(decision, renewal, rows =>
                {
                    foreach (var row in rows)
                    {
                        row["machineIdentifier"] = "studio";
                        row["librarySectionUUID"] = "section-fixture";
                        row["librarySectionID"] = "9";
                        row["accessible"] = 1;
                        row["exists"] = true;
                    }
                    rows[0]["size"] = 1;
                    rows[3]["size"] = ExpectedSize;
                    rows[3]["key"] = "/library/parts/17/1234/file.wav";
                }, true));
        }
    }
}
