import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { after, before, beforeEach, test } from "node:test";
import { initializeTestEnvironment, assertSucceeds, assertFails } from "@firebase/rules-unit-testing";
import { collection, doc, getDoc, getDocs, setDoc, updateDoc, deleteDoc, serverTimestamp, Timestamp, arrayUnion, increment } from "firebase/firestore";

const projectId = "demo-campus-security";
let env;
const token = { email_verified: true };
const user = (uid, claims = token) => env.authenticatedContext(uid, claims).firestore();
const guest = () => env.unauthenticatedContext().firestore();
const at = (db, path) => doc(db, path);
const admin = () => user("admin", { ...token, admin: true });
const profile = (name, group, extra = {}) => ({
  name, group, email: name + "@example.invalid", phone: "", role: "student",
  membershipVerified: true, unionPoints: 0, ...extra
});
const event = {
  title: "Test event", description: "", location: "", points: 10, organizerId: "activist",
  organizerRole: "activist", participants: ["alice"], registeredAt: { alice: Timestamp.fromMillis(1) },
  attended: [], finalized: false, endTime: Timestamp.fromMillis(4102444800000)
};
before(async () => {
  assert.ok(process.env.FIRESTORE_EMULATOR_HOST, "Run against the local emulator only");
  env = await initializeTestEnvironment({ projectId,
    firestore: { rules: readFileSync(new URL("./firestore.rules", import.meta.url), "utf8") } });
});
after(async () => { if (env) await env.cleanup(); });
beforeEach(async () => {
  await env.clearFirestore();
  await env.withSecurityRulesDisabled(async ctx => {
    const db = ctx.firestore();
    const fixtures = {
      "users/alice": profile("Alice", "A"),
      "users/bob": profile("Bob", "B"),
      "users/activist": profile("Activist", "A", { role: "activist" }),
      "users/head": profile("Head", "A", { groupRole: "head" }),
      "users/pending": profile("Pending", "A", { membershipVerified: false }),
      "users/legacyAdmin": profile("Legacy", "B", { role: "admin" }),
      "users/admin": profile("Admin", "A", { role: "admin" }),
      "public_profiles/alice": { name: "Alice", group: "A" },
      "groups/A": { name: "A", code: "fixture-only" },
      "groups/B": { name: "B" },
      "group_directory/A": { name: "A" },
      "groups/A/chat/msg": { authorId: "alice", authorName: "Alice", text: "Message", createdAt: Timestamp.fromMillis(1) },
      "groups/A/materials/m": { title: "Fixture", createdBy: "head", createdAt: Timestamp.fromMillis(1) },
      "news/n": { title: "Public" },
      "events/e": event,
      "events/done": { ...event, finalized: true },
      "support_tickets/t": { uid: "alice", status: "new", message: "Fixture" },
      "secret/x": { value: "fixture" }
    };
    await Promise.all(Object.entries(fixtures).map(([p, data]) => setDoc(at(db, p), data)));
  });
});
test("private profile access, public projection and admin claim", async () => {
  await assertSucceeds(getDoc(at(user("alice"), "users/alice")));
  await assertFails(getDoc(at(user("alice"), "users/bob")));
  await assertFails(getDocs(collection(user("alice"), "users")));
  await assertFails(getDoc(at(guest(), "users/alice")));
  await assertFails(getDoc(at(user("legacyAdmin"), "users/alice")));
  await assertFails(getDoc(at(user("admin", {admin:true,email_verified:false}), "users/alice")));
  await assertSucceeds(getDocs(collection(admin(), "users")));
  await assertSucceeds(getDoc(at(user("bob"), "public_profiles/alice")));
  await assertFails(setDoc(at(user("alice"), "public_profiles/alice"), { email: "fake" }));
});
test("profile allowlist, no direct membership/role/points/canonical email changes", async () => {
  const ref = at(user("alice"), "users/alice");
  await assertSucceeds(updateDoc(ref, { name: "Alice Updated", phone: "1234567890", subgroup: 1 }));
  for (const patch of [{ role:"admin" }, { membershipVerified:true, group:"B" }, { emailVerified:true },
    { email:"other@example.invalid" }, { unionPoints:20 }, { unexpected:true }, { name: "" }]) {
    await assertFails(updateDoc(ref, patch));
  }
  await assertFails(setDoc(at(user("new"),"users/new"), profile("New","A")));
  await assertFails(deleteDoc(ref));
  await assertFails(updateDoc(at(user("activist"), "users/bob"), { unionPoints: increment(10) }));
});
test("group secrets unavailable outside admins; verified membership protects group content", async () => {
  await assertSucceeds(getDoc(at(guest(), "group_directory/A")));
  await assertFails(getDoc(at(guest(), "groups/A")));
  await assertFails(getDocs(collection(user("alice"), "groups")));
  await assertSucceeds(getDoc(at(admin(), "groups/A")));
  await assertSucceeds(getDoc(at(user("alice"), "groups/A/chat/msg")));
  await assertFails(getDoc(at(user("bob"), "groups/A/chat/msg")));
  await assertFails(getDoc(at(user("pending"), "groups/A/chat/msg")));
  await assertFails(getDoc(at(user("alice", {email_verified:false}), "groups/A/chat/msg")));
  await assertFails(deleteDoc(at(user("bob"), "groups/A/materials/m")));
  await assertSucceeds(deleteDoc(at(user("head"), "groups/A/materials/m")));
});
test("chat identity and server timestamp", async () => {
  const ref = at(user("alice"), "groups/A/chat/new");
  const good = {authorId:"alice",authorName:"Alice",text:"Test",createdAt:serverTimestamp()};
  await assertFails(setDoc(ref,{...good,authorId:"bob"}));
  await assertFails(setDoc(ref,{...good,authorName:"Bob"}));
  await assertFails(setDoc(ref,{...good,createdAt:Timestamp.fromMillis(1)}));
  await assertFails(setDoc(ref,{...good,text:"x".repeat(1001)}));
  await assertSucceeds(setDoc(ref,good));
});
test("events enforce organizer, ownership, registration and immutable finalization", async () => {
  const ref = at(user("bob"), "events/e");
  await assertFails(updateDoc(ref,{participants:arrayUnion("head")}));
  await assertFails(updateDoc(ref,{participants:arrayUnion("bob"),"registeredAt.bob":Timestamp.fromMillis(1)}));
  await assertSucceeds(updateDoc(ref,{participants:arrayUnion("bob"),"registeredAt.bob":serverTimestamp()}));
  const manager = at(user("activist"),"events/e");
  await assertSucceeds(updateDoc(manager,{title:"New title",points:20}));
  await assertFails(updateDoc(manager,{points:21}));
  await assertFails(updateDoc(manager,{points:-1}));
  await assertFails(updateDoc(manager,{organizerId:"bob"}));
  await assertFails(updateDoc(manager,{attended:["head"]}));
  await assertSucceeds(updateDoc(manager,{attended:["alice"]}));
  await assertFails(updateDoc(manager,{finalized:true}));
  await assertFails(updateDoc(at(admin(),"events/done"),{finalized:false}));
  const fresh = {...event, participants:[], registeredAt:{}, attended:[], createdAt:Timestamp.fromMillis(1)};
  await assertFails(setDoc(at(user("alice"),"events/new"), {...fresh,organizerId:"alice"}));
  await assertSucceeds(setDoc(at(user("activist"),"events/new"),fresh));
});
test("support isolation and default deny", async () => {
  await assertSucceeds(getDoc(at(user("alice"),"support_tickets/t")));
  await assertFails(getDoc(at(user("bob"),"support_tickets/t")));
  await assertFails(updateDoc(at(user("alice"),"support_tickets/t"),{status:"resolved"}));
  await assertSucceeds(getDoc(at(guest(),"news/n")));
  await assertFails(getDoc(at(admin(),"secret/x")));
  await assertFails(setDoc(at(admin(),"secret/y"),{value:1}));
});
