(function dartProgram(){function copyProperties(a,b){var s=Object.keys(a)
for(var r=0;r<s.length;r++){var q=s[r]
b[q]=a[q]}}function mixinPropertiesHard(a,b){var s=Object.keys(a)
for(var r=0;r<s.length;r++){var q=s[r]
if(!b.hasOwnProperty(q)){b[q]=a[q]}}}function mixinPropertiesEasy(a,b){Object.assign(b,a)}var z=function(){var s=function(){}
s.prototype={p:{}}
var r=new s()
if(!(Object.getPrototypeOf(r)&&Object.getPrototypeOf(r).p===s.prototype.p))return false
try{if(typeof navigator!="undefined"&&typeof navigator.userAgent=="string"&&navigator.userAgent.indexOf("Chrome/")>=0)return true
if(typeof version=="function"&&version.length==0){var q=version()
if(/^\d+\.\d+\.\d+\.\d+$/.test(q))return true}}catch(p){}return false}()
function inherit(a,b){a.prototype.constructor=a
a.prototype["$i"+a.name]=a
if(b!=null){if(z){Object.setPrototypeOf(a.prototype,b.prototype)
return}var s=Object.create(b.prototype)
copyProperties(a.prototype,s)
a.prototype=s}}function inheritMany(a,b){for(var s=0;s<b.length;s++){inherit(b[s],a)}}function mixinEasy(a,b){mixinPropertiesEasy(b.prototype,a.prototype)
a.prototype.constructor=a}function mixinHard(a,b){mixinPropertiesHard(b.prototype,a.prototype)
a.prototype.constructor=a}function lazy(a,b,c,d){var s=a
a[b]=s
a[c]=function(){if(a[b]===s){a[b]=d()}a[c]=function(){return this[b]}
return a[b]}}function lazyFinal(a,b,c,d){var s=a
a[b]=s
a[c]=function(){if(a[b]===s){var r=d()
if(a[b]!==s){A.jE(b)}a[b]=r}var q=a[b]
a[c]=function(){return q}
return q}}function makeConstList(a,b){if(b!=null)A.M(a,b)
a.$flags=7
return a}function convertToFastObject(a){function t(){}t.prototype=a
new t()
return a}function convertAllToFastObject(a){for(var s=0;s<a.length;++s){convertToFastObject(a[s])}}var y=0
function instanceTearOffGetter(a,b){var s=null
return a?function(c){if(s===null)s=A.eT(b)
return new s(c,this)}:function(){if(s===null)s=A.eT(b)
return new s(this,null)}}function staticTearOffGetter(a){var s=null
return function(){if(s===null)s=A.eT(a).prototype
return s}}var x=0
function tearOffParameters(a,b,c,d,e,f,g,h,i,j){if(typeof h=="number"){h+=x}return{co:a,iS:b,iI:c,rC:d,dV:e,cs:f,fs:g,fT:h,aI:i||0,nDA:j}}function installStaticTearOff(a,b,c,d,e,f,g,h){var s=tearOffParameters(a,true,false,c,d,e,f,g,h,false)
var r=staticTearOffGetter(s)
a[b]=r}function installInstanceTearOff(a,b,c,d,e,f,g,h,i,j){c=!!c
var s=tearOffParameters(a,false,c,d,e,f,g,h,i,!!j)
var r=instanceTearOffGetter(c,s)
a[b]=r}function setOrUpdateInterceptorsByTag(a){var s=v.interceptorsByTag
if(!s){v.interceptorsByTag=a
return}copyProperties(a,s)}function setOrUpdateLeafTags(a){var s=v.leafTags
if(!s){v.leafTags=a
return}copyProperties(a,s)}function updateTypes(a){var s=v.types
var r=s.length
s.push.apply(s,a)
return r}function updateHolder(a,b){copyProperties(b,a)
return a}var hunkHelpers=function(){var s=function(a,b,c,d,e){return function(f,g,h,i){return installInstanceTearOff(f,g,a,b,c,d,[h],i,e,false)}},r=function(a,b,c,d){return function(e,f,g,h){return installStaticTearOff(e,f,a,b,c,[g],h,d)}}
return{inherit:inherit,inheritMany:inheritMany,mixin:mixinEasy,mixinHard:mixinHard,installStaticTearOff:installStaticTearOff,installInstanceTearOff:installInstanceTearOff,_instance_0u:s(0,0,null,["$0"],0),_instance_1u:s(0,1,null,["$1"],0),_instance_2u:s(0,2,null,["$2"],0),_instance_0i:s(1,0,null,["$0"],0),_instance_1i:s(1,1,null,["$1"],0),_instance_2i:s(1,2,null,["$2"],0),_static_0:r(0,null,["$0"],0),_static_1:r(1,null,["$1"],0),_static_2:r(2,null,["$2"],0),makeConstList:makeConstList,lazy:lazy,lazyFinal:lazyFinal,updateHolder:updateHolder,convertToFastObject:convertToFastObject,updateTypes:updateTypes,setOrUpdateInterceptorsByTag:setOrUpdateInterceptorsByTag,setOrUpdateLeafTags:setOrUpdateLeafTags}}()
function initializeDeferredHunk(a){x=v.types.length
a(hunkHelpers,v,w,$)}var J={
eX(a,b,c,d){return{i:a,p:b,e:c,x:d}},
ea(a){var s,r,q,p,o,n="_$dart_js",m=a[v.dispatchPropertyName]
if(m==null)if($.eU==null){A.ju()
m=a[v.dispatchPropertyName]}if(m!=null){s=m.p
if(!1===s)return m.i
if(!0===s)return a
r=Object.getPrototypeOf(a)
if(s===r)return m.i
if(m.e===r)throw A.d(A.fs("Return interceptor for "+A.c(s(a,m))))}q=a.constructor
if(q==null)p=null
else{o=$.dO
if(o==null)o=$.dO=A.e9(n)
p=q[o]}if(p!=null)return p
p=A.jz(a)
if(p!=null)return p
if(typeof a=="function")return B.O
s=Object.getPrototypeOf(a)
if(s==null)return B.C
if(s===Object.prototype)return B.C
if(typeof q=="function"){o=$.dO
if(o==null)o=$.dO=A.e9(n)
Object.defineProperty(q,o,{value:B.u,enumerable:false,writable:true,configurable:true})
return B.u}return B.u},
hC(a,b){if(a<0||a>4294967295)throw A.d(A.ad(a,0,4294967295,"length",null))
return J.hE(new Array(a),b)},
hD(a,b){if(a<0)throw A.d(A.a9("Length must be a non-negative integer: "+a,null))
return A.M(new Array(a),b.h("A<0>"))},
hE(a,b){var s=A.M(a,b.h("A<0>"))
s.$flags=1
return s},
aR(a){if(typeof a=="number"){if(Math.floor(a)==a)return J.bm.prototype
return J.ce.prototype}if(typeof a=="string")return J.aZ.prototype
if(a==null)return J.bn.prototype
if(typeof a=="boolean")return J.cd.prototype
if(Array.isArray(a))return J.A.prototype
if(typeof a!="object"){if(typeof a=="function")return J.S.prototype
if(typeof a=="symbol")return J.aD.prototype
if(typeof a=="bigint")return J.aC.prototype
return a}if(a instanceof A.j)return a
return J.ea(a)},
e6(a){if(typeof a=="string")return J.aZ.prototype
if(a==null)return a
if(Array.isArray(a))return J.A.prototype
if(typeof a!="object"){if(typeof a=="function")return J.S.prototype
if(typeof a=="symbol")return J.aD.prototype
if(typeof a=="bigint")return J.aC.prototype
return a}if(a instanceof A.j)return a
return J.ea(a)},
e7(a){if(a==null)return a
if(Array.isArray(a))return J.A.prototype
if(typeof a!="object"){if(typeof a=="function")return J.S.prototype
if(typeof a=="symbol")return J.aD.prototype
if(typeof a=="bigint")return J.aC.prototype
return a}if(a instanceof A.j)return a
return J.ea(a)},
e8(a){if(a==null)return a
if(typeof a!="object"){if(typeof a=="function")return J.S.prototype
if(typeof a=="symbol")return J.aD.prototype
if(typeof a=="bigint")return J.aC.prototype
return a}if(a instanceof A.j)return a
return J.ea(a)},
f_(a,b){if(a==null)return b==null
if(typeof a!="object")return b!=null&&a===b
return J.aR(a).F(a,b)},
f0(a,b){if(typeof b==="number")if(Array.isArray(a)||typeof a=="string"||A.jx(a,a[v.dispatchPropertyName]))if(b>>>0===b&&b<a.length)return a[b]
return J.e6(a).i(a,b)},
f1(a,b,c){return J.e8(a).bD(a,b,c)},
bg(a,b){return J.e7(a).t(a,b)},
eA(a){return J.e8(a).b3(a)},
f2(a,b,c){return J.e8(a).a9(a,b,c)},
hn(a,b){return J.e7(a).V(a,b)},
eB(a){return J.e8(a).gH(a)},
cO(a){return J.aR(a).gu(a)},
cP(a){return J.e7(a).gA(a)},
aV(a){return J.e6(a).gm(a)},
eC(a){return J.aR(a).gq(a)},
ho(a,b,c){return J.e7(a).X(a,b,c)},
Z(a){return J.aR(a).k(a)},
p:function p(){},
cd:function cd(){},
bn:function bn(){},
y:function y(){},
an:function an(){},
cs:function cs(){},
bE:function bE(){},
S:function S(){},
aC:function aC(){},
aD:function aD(){},
A:function A(a){this.$ti=a},
cc:function cc(){},
da:function da(a){this.$ti=a},
bh:function bh(a,b,c){var _=this
_.a=a
_.b=b
_.c=0
_.d=null
_.$ti=c},
cf:function cf(){},
bm:function bm(){},
ce:function ce(){},
aZ:function aZ(){}},A={eF:function eF(){},
hF(a){return new A.bo("Field '"+a+"' has not been initialized.")},
fq(a,b){a=a+b&536870911
a=a+((a&524287)<<10)&536870911
return a^a>>>6},
hY(a){a=a+((a&67108863)<<3)&536870911
a^=a>>>11
return a+((a&16383)<<15)&536870911},
eS(a,b,c){return a},
eV(a){var s,r
for(s=$.X.length,r=0;r<s;++r)if(a===$.X[r])return!0
return!1},
hH(a,b,c,d){if(t.d.b(a))return new A.bj(a,b,c.h("@<0>").l(d).h("bj<1,2>"))
return new A.ab(a,b,c.h("@<0>").l(d).h("ab<1,2>"))},
b6:function b6(a){this.a=0
this.b=a},
bo:function bo(a){this.a=a},
di:function di(){},
m:function m(){},
aa:function aa(){},
aF:function aF(a,b,c){var _=this
_.a=a
_.b=b
_.c=0
_.d=null
_.$ti=c},
ab:function ab(a,b,c){this.a=a
this.b=b
this.$ti=c},
bj:function bj(a,b,c){this.a=a
this.b=b
this.$ti=c},
bt:function bt(a,b,c){var _=this
_.a=null
_.b=a
_.c=b
_.$ti=c},
ac:function ac(a,b,c){this.a=a
this.b=b
this.$ti=c},
aJ:function aJ(a,b,c){this.a=a
this.b=b
this.$ti=c},
bH:function bH(a,b,c){this.a=a
this.b=b
this.$ti=c},
O:function O(){},
h6(a){var s=A.h5(a)
if(s!=null)return s
return"minified:"+a},
jx(a,b){var s
if(b!=null){s=b.x
if(s!=null)return s}return t.da.b(a)},
c(a){var s
if(typeof a=="string")return a
if(typeof a=="number"){if(a!==0)return""+a}else if(!0===a)return"true"
else if(!1===a)return"false"
else if(a==null)return"null"
s=J.Z(a)
return s},
bB(a){var s,r=$.fi
if(r==null)r=$.fi=Symbol("identityHashCode")
s=a[r]
if(s==null){s=Math.random()*0x3fffffff|0
a[r]=s}return s},
ct(a){var s,r,q,p
if(a instanceof A.j)return A.W(A.bd(a),null)
s=J.aR(a)
if(s===B.N||s===B.P||t.cr.b(a)){r=B.w(a)
if(r!=="Object"&&r!=="")return r
q=a.constructor
if(typeof q=="function"){p=q.name
if(typeof p=="string"&&p!=="Object"&&p!=="")return p}}return A.W(A.bd(a),null)},
hS(a){var s,r,q
if(typeof a=="number"||A.e0(a))return J.Z(a)
if(typeof a=="string")return JSON.stringify(a)
if(a instanceof A.al)return a.k(0)
s=$.hm()
for(r=0;r<1;++r){q=s[r].c6(a)
if(q!=null)return q}return"Instance of '"+A.ct(a)+"'"},
hT(a,b,c){var s,r,q,p
if(c<=500&&b===0&&c===a.length)return String.fromCharCode.apply(null,a)
for(s=b,r="";s<c;s=q){q=s+500
p=q<c?q:c
r+=String.fromCharCode.apply(null,a.subarray(s,p))}return r},
U(a){if(a.date===void 0)a.date=new Date(a.a)
return a.date},
hR(a){return a.c?A.U(a).getUTCFullYear()+0:A.U(a).getFullYear()+0},
hP(a){return a.c?A.U(a).getUTCMonth()+1:A.U(a).getMonth()+1},
hL(a){return a.c?A.U(a).getUTCDate()+0:A.U(a).getDate()+0},
hM(a){return a.c?A.U(a).getUTCHours()+0:A.U(a).getHours()+0},
hO(a){return a.c?A.U(a).getUTCMinutes()+0:A.U(a).getMinutes()+0},
hQ(a){return a.c?A.U(a).getUTCSeconds()+0:A.U(a).getSeconds()+0},
hN(a){return a.c?A.U(a).getUTCMilliseconds()+0:A.U(a).getMilliseconds()+0},
hK(a){var s=a.$thrownJsError
if(s==null)return null
return A.av(s)},
fj(a,b){var s
if(a.$thrownJsError==null){s=new Error()
A.D(a,s)
a.$thrownJsError=s
s.stack=b.k(0)}},
jr(a){throw A.d(A.jd(a))},
e(a,b){if(a==null)J.aV(a)
throw A.d(A.cL(a,b))},
cL(a,b){var s,r="index"
if(!A.fN(b))return new A.a3(!0,b,r,null)
s=A.r(J.aV(a))
if(b<0||b>=s)return A.f9(b,s,a,r)
return A.hU(b,r)},
jm(a,b,c){if(a<0||a>c)return A.ad(a,0,c,"start",null)
if(b!=null)if(b<a||b>c)return A.ad(b,a,c,"end",null)
return new A.a3(!0,b,"end",null)},
jd(a){return new A.a3(!0,a,null,null)},
d(a){return A.D(a,new Error())},
D(a,b){var s
if(a==null)a=new A.ae()
b.dartException=a
s=A.jF
if("defineProperty" in Object){Object.defineProperty(b,"message",{get:s})
b.name=""}else b.toString=s
return b},
jF(){return J.Z(this.dartException)},
Y(a,b){throw A.D(a,b==null?new Error():b)},
a1(a,b,c){var s
if(b==null)b=0
if(c==null)c=0
s=Error()
A.Y(A.iC(a,b,c),s)},
iC(a,b,c){var s,r,q,p,o,n,m,l,k
if(typeof b=="string")s=b
else{r="[]=;add;removeWhere;retainWhere;removeRange;setRange;setInt8;setInt16;setInt32;setUint8;setUint16;setUint32;setFloat32;setFloat64".split(";")
q=r.length
p=b
if(p>q){c=p/q|0
p%=q}s=r[p]}o=typeof c=="string"?c:"modify;remove from;add to".split(";")[c]
n=t.cK.b(a)?"list":"ByteData"
m=a.$flags|0
l="a "
if((m&4)!==0)k="constant "
else if((m&2)!==0){k="unmodifiable "
l="an "}else k=(m&1)!==0?"fixed-length ":""
return new A.bF("'"+s+"': Cannot "+o+" "+l+k+n)},
bf(a){throw A.d(A.aX(a))},
af(a){var s,r,q,p,o,n
a=A.jD(a.replace(String({}),"$receiver$"))
s=a.match(/\\\$[a-zA-Z]+\\\$/g)
if(s==null)s=A.M([],t.s)
r=s.indexOf("\\$arguments\\$")
q=s.indexOf("\\$argumentsExpr\\$")
p=s.indexOf("\\$expr\\$")
o=s.indexOf("\\$method\\$")
n=s.indexOf("\\$receiver\\$")
return new A.dn(a.replace(new RegExp("\\\\\\$arguments\\\\\\$","g"),"((?:x|[^x])*)").replace(new RegExp("\\\\\\$argumentsExpr\\\\\\$","g"),"((?:x|[^x])*)").replace(new RegExp("\\\\\\$expr\\\\\\$","g"),"((?:x|[^x])*)").replace(new RegExp("\\\\\\$method\\\\\\$","g"),"((?:x|[^x])*)").replace(new RegExp("\\\\\\$receiver\\\\\\$","g"),"((?:x|[^x])*)"),r,q,p,o,n)},
dp(a){return function($expr$){var $argumentsExpr$="$arguments$"
try{$expr$.$method$($argumentsExpr$)}catch(s){return s.message}}(a)},
fr(a){return function($expr$){try{$expr$.$method$}catch(s){return s.message}}(a)},
eG(a,b){var s=b==null,r=s?null:b.method
return new A.cg(a,r,s?null:b.receiver)},
N(a){var s
if(a==null)return new A.dh(a)
if(a instanceof A.bl){s=a.a
return A.aw(a,s==null?A.P(s):s)}if(typeof a!=="object")return a
if("dartException" in a)return A.aw(a,a.dartException)
return A.jc(a)},
aw(a,b){if(t.C.b(b))if(b.$thrownJsError==null)b.$thrownJsError=a
return b},
jc(a){var s,r,q,p,o,n,m,l,k,j,i,h,g
if(!("message" in a))return a
s=a.message
if("number" in a&&typeof a.number=="number"){r=a.number
q=r&65535
if((B.h.a8(r,16)&8191)===10)switch(q){case 438:return A.aw(a,A.eG(A.c(s)+" (Error "+q+")",null))
case 445:case 5007:A.c(s)
return A.aw(a,new A.bA())}}if(a instanceof TypeError){p=$.h8()
o=$.h9()
n=$.ha()
m=$.hb()
l=$.he()
k=$.hf()
j=$.hd()
$.hc()
i=$.hh()
h=$.hg()
g=p.C(s)
if(g!=null)return A.aw(a,A.eG(A.h(s),g))
else{g=o.C(s)
if(g!=null){g.method="call"
return A.aw(a,A.eG(A.h(s),g))}else if(n.C(s)!=null||m.C(s)!=null||l.C(s)!=null||k.C(s)!=null||j.C(s)!=null||m.C(s)!=null||i.C(s)!=null||h.C(s)!=null){A.h(s)
return A.aw(a,new A.bA())}}return A.aw(a,new A.cA(typeof s=="string"?s:""))}if(a instanceof RangeError){if(typeof s=="string"&&s.indexOf("call stack")!==-1)return new A.bD()
s=function(b){try{return String(b)}catch(f){}return null}(a)
return A.aw(a,new A.a3(!1,null,null,typeof s=="string"?s.replace(/^RangeError:\s*/,""):s))}if(typeof InternalError=="function"&&a instanceof InternalError)if(typeof s=="string"&&s==="too much recursion")return new A.bD()
return a},
av(a){var s
if(a instanceof A.bl)return a.b
if(a==null)return new A.bU(a)
s=a.$cachedTrace
if(s!=null)return s
s=new A.bU(a)
if(typeof a==="object")a.$cachedTrace=s
return s},
et(a){if(a==null)return J.cO(a)
if(typeof a=="object")return A.bB(a)
return J.cO(a)},
jn(a,b){var s,r,q,p=a.length
for(s=0;s<p;s=q){r=s+1
q=r+1
b.v(0,a[s],a[r])}return b},
iN(a,b,c,d,e,f){t.Z.a(a)
switch(A.r(b)){case 0:return a.$0()
case 1:return a.$1(c)
case 2:return a.$2(c,d)
case 3:return a.$3(c,d,e)
case 4:return a.$4(c,d,e,f)}throw A.d(A.a6("Unsupported number of arguments for wrapped closure"))},
c1(a,b){var s=a.$identity
if(!!s)return s
s=A.jk(a,b)
a.$identity=s
return s},
jk(a,b){var s
switch(b){case 0:s=a.$0
break
case 1:s=a.$1
break
case 2:s=a.$2
break
case 3:s=a.$3
break
case 4:s=a.$4
break
default:s=null}if(s!=null)return s.bind(a)
return function(c,d,e){return function(f,g,h,i){return e(c,d,f,g,h,i)}}(a,b,A.iN)},
hw(a2){var s,r,q,p,o,n,m,l,k,j,i=a2.co,h=a2.iS,g=a2.iI,f=a2.nDA,e=a2.aI,d=a2.fs,c=a2.cs,b=d[0],a=c[0],a0=i[b],a1=a2.fT
a1.toString
s=h?Object.create(new A.cv().constructor.prototype):Object.create(new A.aW(null,null).constructor.prototype)
s.$initialize=s.constructor
r=h?function static_tear_off(){this.$initialize()}:function tear_off(a3,a4){this.$initialize(a3,a4)}
s.constructor=r
r.prototype=s
s.$_name=b
s.$_target=a0
q=!h
if(q)p=A.f7(b,a0,g,f)
else{s.$static_name=b
p=a0}s.$S=A.hs(a1,h,g)
s[a]=p
for(o=p,n=1;n<d.length;++n){m=d[n]
if(typeof m=="string"){l=i[m]
k=m
m=l}else k=""
j=c[n]
if(j!=null){if(q)m=A.f7(k,m,g,f)
s[j]=m}if(n===e)o=m}s.$C=o
s.$R=a2.rC
s.$D=a2.dV
return r},
hs(a,b,c){if(typeof a=="number")return a
if(typeof a=="string"){if(b)throw A.d("Cannot compute signature for static tearoff.")
return function(d,e){return function(){return e(this,d)}}(a,A.hp)}throw A.d("Error in functionType of tearoff")},
ht(a,b,c,d){var s=A.f6
switch(b?-1:a){case 0:return function(e,f){return function(){return f(this)[e]()}}(c,s)
case 1:return function(e,f){return function(g){return f(this)[e](g)}}(c,s)
case 2:return function(e,f){return function(g,h){return f(this)[e](g,h)}}(c,s)
case 3:return function(e,f){return function(g,h,i){return f(this)[e](g,h,i)}}(c,s)
case 4:return function(e,f){return function(g,h,i,j){return f(this)[e](g,h,i,j)}}(c,s)
case 5:return function(e,f){return function(g,h,i,j,k){return f(this)[e](g,h,i,j,k)}}(c,s)
default:return function(e,f){return function(){return e.apply(f(this),arguments)}}(d,s)}},
f7(a,b,c,d){if(c)return A.hv(a,b,d)
return A.ht(b.length,d,a,b)},
hu(a,b,c,d){var s=A.f6,r=A.hq
switch(b?-1:a){case 0:throw A.d(new A.cu("Intercepted function with no arguments."))
case 1:return function(e,f,g){return function(){return f(this)[e](g(this))}}(c,r,s)
case 2:return function(e,f,g){return function(h){return f(this)[e](g(this),h)}}(c,r,s)
case 3:return function(e,f,g){return function(h,i){return f(this)[e](g(this),h,i)}}(c,r,s)
case 4:return function(e,f,g){return function(h,i,j){return f(this)[e](g(this),h,i,j)}}(c,r,s)
case 5:return function(e,f,g){return function(h,i,j,k){return f(this)[e](g(this),h,i,j,k)}}(c,r,s)
case 6:return function(e,f,g){return function(h,i,j,k,l){return f(this)[e](g(this),h,i,j,k,l)}}(c,r,s)
default:return function(e,f,g){return function(){var q=[g(this)]
Array.prototype.push.apply(q,arguments)
return e.apply(f(this),q)}}(d,r,s)}},
hv(a,b,c){var s,r
if($.f4==null)$.f4=A.f3("interceptor")
if($.f5==null)$.f5=A.f3("receiver")
s=b.length
r=A.hu(s,c,a,b)
return r},
eT(a){return A.hw(a)},
hp(a,b){return A.dV(v.typeUniverse,A.bd(a.a),b)},
f6(a){return a.a},
hq(a){return a.b},
f3(a){var s,r,q,p=new A.aW("receiver","interceptor"),o=Object.getOwnPropertyNames(p)
o.$flags=1
s=o
for(o=s.length,r=0;r<o;++r){q=s[r]
if(p[q]===a)return q}throw A.d(A.a9("Field name "+a+" not found.",null))},
e9(a){return v.getIsolateTag(a)},
k5(a,b,c){Object.defineProperty(a,b,{value:c,enumerable:false,writable:true,configurable:true})},
jz(a){var s,r,q,p,o,n=A.h($.h0.$1(a)),m=$.e4[n]
if(m!=null){Object.defineProperty(a,v.dispatchPropertyName,{value:m,enumerable:false,writable:true,configurable:true})
return m.i}s=$.ef[n]
if(s!=null)return s
r=v.interceptorsByTag[n]
if(r==null){q=A.dY($.fV.$2(a,n))
if(q!=null){m=$.e4[q]
if(m!=null){Object.defineProperty(a,v.dispatchPropertyName,{value:m,enumerable:false,writable:true,configurable:true})
return m.i}s=$.ef[q]
if(s!=null)return s
r=v.interceptorsByTag[q]
n=q}}if(r==null)return null
s=r.prototype
p=n[0]
if(p==="!"){m=A.es(s)
$.e4[n]=m
Object.defineProperty(a,v.dispatchPropertyName,{value:m,enumerable:false,writable:true,configurable:true})
return m.i}if(p==="~"){$.ef[n]=s
return s}if(p==="-"){o=A.es(s)
Object.defineProperty(Object.getPrototypeOf(a),v.dispatchPropertyName,{value:o,enumerable:false,writable:true,configurable:true})
return o.i}if(p==="+")return A.h2(a,s)
if(p==="*")throw A.d(A.fs(n))
if(v.leafTags[n]===true){o=A.es(s)
Object.defineProperty(Object.getPrototypeOf(a),v.dispatchPropertyName,{value:o,enumerable:false,writable:true,configurable:true})
return o.i}else return A.h2(a,s)},
h2(a,b){var s=Object.getPrototypeOf(a)
Object.defineProperty(s,v.dispatchPropertyName,{value:J.eX(b,s,null,null),enumerable:false,writable:true,configurable:true})
return b},
es(a){return J.eX(a,!1,null,!!a.$iT)},
jB(a,b,c){var s=b.prototype
if(v.leafTags[a]===true)return A.es(s)
else return J.eX(s,c,null,null)},
ju(){if(!0===$.eU)return
$.eU=!0
A.jv()},
jv(){var s,r,q,p,o,n,m,l
$.e4=Object.create(null)
$.ef=Object.create(null)
A.jt()
s=v.interceptorsByTag
r=Object.getOwnPropertyNames(s)
if(typeof window!="undefined"){window
q=function(){}
for(p=0;p<r.length;++p){o=r[p]
n=$.h3.$1(o)
if(n!=null){m=A.jB(o,s[o],n)
if(m!=null){Object.defineProperty(n,v.dispatchPropertyName,{value:m,enumerable:false,writable:true,configurable:true})
q.prototype=n}}}}for(p=0;p<r.length;++p){o=r[p]
if(/^[A-Za-z_]/.test(o)){l=s[o]
s["!"+o]=l
s["~"+o]=l
s["-"+o]=l
s["+"+o]=l
s["*"+o]=l}}},
jt(){var s,r,q,p,o,n,m=B.F()
m=A.bc(B.G,A.bc(B.H,A.bc(B.x,A.bc(B.x,A.bc(B.I,A.bc(B.J,A.bc(B.K(B.w),m)))))))
if(typeof dartNativeDispatchHooksTransformer!="undefined"){s=dartNativeDispatchHooksTransformer
if(typeof s=="function")s=[s]
if(Array.isArray(s))for(r=0;r<s.length;++r){q=s[r]
if(typeof q=="function")m=q(m)||m}}p=m.getTag
o=m.getUnknownTag
n=m.prototypeForTag
$.h0=new A.ec(p)
$.fV=new A.ed(o)
$.h3=new A.ee(n)},
bc(a,b){return a(b)||b},
jl(a,b){var s=b.length,r=v.rttc[""+s+";"+a]
if(r==null)return null
if(s===0)return r
if(s===r.length)return r.apply(null,b)
return r(b)},
jD(a){if(/[[\]{}()*+?.\\^$|]/.test(a))return a.replace(/[[\]{}()*+?.\\^$|]/g,"\\$&")
return a},
bC:function bC(){},
dn:function dn(a,b,c,d,e,f){var _=this
_.a=a
_.b=b
_.c=c
_.d=d
_.e=e
_.f=f},
bA:function bA(){},
cg:function cg(a,b,c){this.a=a
this.b=b
this.c=c},
cA:function cA(a){this.a=a},
dh:function dh(a){this.a=a},
bl:function bl(a,b){this.a=a
this.b=b},
bU:function bU(a){this.a=a
this.b=null},
al:function al(){},
c5:function c5(){},
c6:function c6(){},
cx:function cx(){},
cv:function cv(){},
aW:function aW(a,b){this.a=a
this.b=b},
cu:function cu(a){this.a=a},
aE:function aE(a){var _=this
_.a=0
_.f=_.e=_.d=_.c=_.b=null
_.r=0
_.$ti=a},
dc:function dc(a,b){var _=this
_.a=a
_.b=b
_.d=_.c=null},
bq:function bq(a,b){this.a=a
this.$ti=b},
bp:function bp(a,b,c,d){var _=this
_.a=a
_.b=b
_.c=c
_.d=null
_.$ti=d},
ec:function ec(a){this.a=a},
ed:function ed(a){this.a=a},
ee:function ee(a){this.a=a},
at(a){return a},
hI(a){return new DataView(new ArrayBuffer(a))},
ff(a){return new Uint8Array(a)},
K(a,b,c){return c==null?new Uint8Array(a,b):new Uint8Array(a,b,c)},
aO(a,b,c){if(a>>>0!==a||a>=c)throw A.d(A.cL(b,a))},
iA(a,b,c){var s
if(!(a>>>0!==a))if(b==null)s=a>c
else s=b>>>0!==b||a>b||b>c
else s=!0
if(s)throw A.d(A.jm(a,b,c))
if(b==null)return c
return b},
ap:function ap(){},
b1:function b1(){},
bx:function bx(){},
cJ:function cJ(a){this.a=a},
bu:function bu(){},
E:function E(){},
bv:function bv(){},
bw:function bw(){},
cj:function cj(){},
ck:function ck(){},
cl:function cl(){},
cm:function cm(){},
cn:function cn(){},
co:function co(){},
cp:function cp(){},
by:function by(){},
bz:function bz(){},
bQ:function bQ(){},
bR:function bR(){},
bS:function bS(){},
bT:function bT(){},
eH(a,b){var s=b.c
return s==null?b.c=A.bY(a,"R",[b.x]):s},
fm(a){var s=a.w
if(s===6||s===7)return A.fm(a.x)
return s===11||s===12},
hV(a){return a.as},
aQ(a){return A.dU(v.typeUniverse,a,!1)},
aP(a1,a2,a3,a4){var s,r,q,p,o,n,m,l,k,j,i,h,g,f,e,d,c,b,a,a0=a2.w
switch(a0){case 5:case 1:case 2:case 3:case 4:return a2
case 6:s=a2.x
r=A.aP(a1,s,a3,a4)
if(r===s)return a2
return A.fC(a1,r,!0)
case 7:s=a2.x
r=A.aP(a1,s,a3,a4)
if(r===s)return a2
return A.fB(a1,r,!0)
case 8:q=a2.y
p=A.bb(a1,q,a3,a4)
if(p===q)return a2
return A.bY(a1,a2.x,p)
case 9:o=a2.x
n=A.aP(a1,o,a3,a4)
m=a2.y
l=A.bb(a1,m,a3,a4)
if(n===o&&l===m)return a2
return A.eL(a1,n,l)
case 10:k=a2.x
j=a2.y
i=A.bb(a1,j,a3,a4)
if(i===j)return a2
return A.fD(a1,k,i)
case 11:h=a2.x
g=A.aP(a1,h,a3,a4)
f=a2.y
e=A.j9(a1,f,a3,a4)
if(g===h&&e===f)return a2
return A.fA(a1,g,e)
case 12:d=a2.y
a4+=d.length
c=A.bb(a1,d,a3,a4)
o=a2.x
n=A.aP(a1,o,a3,a4)
if(c===d&&n===o)return a2
return A.eM(a1,n,c,!0)
case 13:b=a2.x
if(b<a4)return a2
a=a3[b-a4]
if(a==null)return a2
return a
default:throw A.d(A.c3("Attempted to substitute unexpected RTI kind "+a0))}},
bb(a,b,c,d){var s,r,q,p,o=b.length,n=A.dW(o)
for(s=!1,r=0;r<o;++r){q=b[r]
p=A.aP(a,q,c,d)
if(p!==q)s=!0
n[r]=p}return s?n:b},
ja(a,b,c,d){var s,r,q,p,o,n,m=b.length,l=A.dW(m)
for(s=!1,r=0;r<m;r+=3){q=b[r]
p=b[r+1]
o=b[r+2]
n=A.aP(a,o,c,d)
if(n!==o)s=!0
l.splice(r,3,q,p,n)}return s?l:b},
j9(a,b,c,d){var s,r=b.a,q=A.bb(a,r,c,d),p=b.b,o=A.bb(a,p,c,d),n=b.c,m=A.ja(a,n,c,d)
if(q===r&&o===p&&m===n)return b
s=new A.cF()
s.a=q
s.b=o
s.c=m
return s},
M(a,b){a[v.arrayRti]=b
return a},
fX(a){var s=a.$S
if(s!=null){if(typeof s=="number")return A.jq(s)
return a.$S()}return null},
jw(a,b){var s
if(A.fm(b))if(a instanceof A.al){s=A.fX(a)
if(s!=null)return s}return A.bd(a)},
bd(a){if(a instanceof A.j)return A.L(a)
if(Array.isArray(a))return A.ah(a)
return A.eO(J.aR(a))},
ah(a){var s=a[v.arrayRti],r=t.q
if(s==null)return r
if(s.constructor!==r.constructor)return r
return s},
L(a){var s=a.$ti
return s!=null?s:A.eO(a)},
eO(a){var s=a.constructor,r=s.$ccache
if(r!=null)return r
return A.iK(a,s)},
iK(a,b){var s=a instanceof A.al?Object.getPrototypeOf(Object.getPrototypeOf(a)).constructor:b,r=A.iq(v.typeUniverse,s.name)
b.$ccache=r
return r},
jq(a){var s,r=v.types,q=r[a]
if(typeof q=="string"){s=A.dU(v.typeUniverse,q,!1)
r[a]=s
return s}return q},
jp(a){return A.au(A.L(a))},
j8(a){var s=a instanceof A.al?A.fX(a):null
if(s!=null)return s
if(t.a4.b(a))return J.eC(a).a
if(Array.isArray(a))return A.ah(a)
return A.bd(a)},
au(a){var s=a.r
return s==null?a.r=new A.dT(a):s},
a2(a){return A.au(A.dU(v.typeUniverse,a,!1))},
iJ(a){var s=this
s.b=A.j6(s)
return s.b(a)},
j6(a){var s,r,q,p,o
if(a===t.K)return A.iT
if(A.aS(a))return A.iX
s=a.w
if(s===6)return A.iG
if(s===1)return A.fP
if(s===7)return A.iO
r=A.j5(a)
if(r!=null)return r
if(s===8){q=a.x
if(a.y.every(A.aS)){a.f="$i"+q
if(q==="t")return A.iR
if(a===t.m)return A.iQ
return A.iW}}else if(s===10){p=A.jl(a.x,a.y)
o=p==null?A.fP:p
return o==null?A.P(o):o}return A.iE},
j5(a){if(a.w===8){if(a===t.S)return A.fN
if(a===t.i||a===t.o)return A.iS
if(a===t.N)return A.iV
if(a===t.y)return A.e0}return null},
iI(a){var s=this,r=A.iD
if(A.aS(s))r=A.iw
else if(s===t.K)r=A.P
else if(A.be(s)){r=A.iF
if(s===t.a3)r=A.dX
else if(s===t.T)r=A.dY
else if(s===t.cG)r=A.is
else if(s===t.ae)r=A.fI
else if(s===t.dd)r=A.it
else if(s===t.b1)r=A.iu}else if(s===t.S)r=A.r
else if(s===t.N)r=A.h
else if(s===t.y)r=A.cK
else if(s===t.o)r=A.iv
else if(s===t.i)r=A.fH
else if(s===t.m)r=A.b
s.a=r
return s.a(a)},
iE(a){var s=this
if(a==null)return A.be(s)
return A.jy(v.typeUniverse,A.jw(a,s),s)},
iG(a){if(a==null)return!0
return this.x.b(a)},
iW(a){var s,r=this
if(a==null)return A.be(r)
s=r.f
if(a instanceof A.j)return!!a[s]
return!!J.aR(a)[s]},
iR(a){var s,r=this
if(a==null)return A.be(r)
if(typeof a!="object")return!1
if(Array.isArray(a))return!0
s=r.f
if(a instanceof A.j)return!!a[s]
return!!J.aR(a)[s]},
iQ(a){var s=this
if(a==null)return!1
if(typeof a=="object"){if(a instanceof A.j)return!!a[s.f]
return!0}if(typeof a=="function")return!0
return!1},
fO(a){if(typeof a=="object"){if(a instanceof A.j)return t.m.b(a)
return!0}if(typeof a=="function")return!0
return!1},
iD(a){var s=this
if(a==null){if(A.be(s))return a}else if(s.b(a))return a
throw A.D(A.fJ(a,s),new Error())},
iF(a){var s=this
if(a==null||s.b(a))return a
throw A.D(A.fJ(a,s),new Error())},
fJ(a,b){return new A.bW("TypeError: "+A.fu(a,A.W(b,null)))},
fu(a,b){return A.cV(a)+": type '"+A.W(A.j8(a),null)+"' is not a subtype of type '"+b+"'"},
a_(a,b){return new A.bW("TypeError: "+A.fu(a,b))},
iO(a){var s=this
return s.x.b(a)||A.eH(v.typeUniverse,s).b(a)},
iT(a){return a!=null},
P(a){if(a!=null)return a
throw A.D(A.a_(a,"Object"),new Error())},
iX(a){return!0},
iw(a){return a},
fP(a){return!1},
e0(a){return!0===a||!1===a},
cK(a){if(!0===a)return!0
if(!1===a)return!1
throw A.D(A.a_(a,"bool"),new Error())},
is(a){if(!0===a)return!0
if(!1===a)return!1
if(a==null)return a
throw A.D(A.a_(a,"bool?"),new Error())},
fH(a){if(typeof a=="number")return a
throw A.D(A.a_(a,"double"),new Error())},
it(a){if(typeof a=="number")return a
if(a==null)return a
throw A.D(A.a_(a,"double?"),new Error())},
fN(a){return typeof a=="number"&&Math.floor(a)===a},
r(a){if(typeof a=="number"&&Math.floor(a)===a)return a
throw A.D(A.a_(a,"int"),new Error())},
dX(a){if(typeof a=="number"&&Math.floor(a)===a)return a
if(a==null)return a
throw A.D(A.a_(a,"int?"),new Error())},
iS(a){return typeof a=="number"},
iv(a){if(typeof a=="number")return a
throw A.D(A.a_(a,"num"),new Error())},
fI(a){if(typeof a=="number")return a
if(a==null)return a
throw A.D(A.a_(a,"num?"),new Error())},
iV(a){return typeof a=="string"},
h(a){if(typeof a=="string")return a
throw A.D(A.a_(a,"String"),new Error())},
dY(a){if(typeof a=="string")return a
if(a==null)return a
throw A.D(A.a_(a,"String?"),new Error())},
b(a){if(A.fO(a))return a
throw A.D(A.a_(a,"JSObject"),new Error())},
iu(a){if(a==null)return a
if(A.fO(a))return a
throw A.D(A.a_(a,"JSObject?"),new Error())},
fS(a,b){var s,r,q
for(s="",r="",q=0;q<a.length;++q,r=", ")s+=r+A.W(a[q],b)
return s},
j1(a,b){var s,r,q,p,o,n,m=a.x,l=a.y
if(""===m)return"("+A.fS(l,b)+")"
s=l.length
r=m.split(",")
q=r.length-s
for(p="(",o="",n=0;n<s;++n,o=", "){p+=o
if(q===0)p+="{"
p+=A.W(l[n],b)
if(q>=0)p+=" "+r[q];++q}return p+"})"},
fK(a3,a4,a5){var s,r,q,p,o,n,m,l,k,j,i,h,g,f,e,d,c,b,a,a0,a1=", ",a2=null
if(a5!=null){s=a5.length
if(a4==null)a4=A.M([],t.s)
else a2=a4.length
r=a4.length
for(q=s;q>0;--q)B.d.t(a4,"T"+(r+q))
for(p=t.X,o="<",n="",q=0;q<s;++q,n=a1){m=a4.length
l=m-1-q
if(!(l>=0))return A.e(a4,l)
o=o+n+a4[l]
k=a5[q]
j=k.w
if(!(j===2||j===3||j===4||j===5||k===p))o+=" extends "+A.W(k,a4)}o+=">"}else o=""
p=a3.x
i=a3.y
h=i.a
g=h.length
f=i.b
e=f.length
d=i.c
c=d.length
b=A.W(p,a4)
for(a="",a0="",q=0;q<g;++q,a0=a1)a+=a0+A.W(h[q],a4)
if(e>0){a+=a0+"["
for(a0="",q=0;q<e;++q,a0=a1)a+=a0+A.W(f[q],a4)
a+="]"}if(c>0){a+=a0+"{"
for(a0="",q=0;q<c;q+=3,a0=a1){a+=a0
if(d[q+1])a+="required "
a+=A.W(d[q+2],a4)+" "+d[q]}a+="}"}if(a2!=null){a4.toString
a4.length=a2}return o+"("+a+") => "+b},
W(a,b){var s,r,q,p,o,n,m,l=a.w
if(l===5)return"erased"
if(l===2)return"dynamic"
if(l===3)return"void"
if(l===1)return"Never"
if(l===4)return"any"
if(l===6){s=a.x
r=A.W(s,b)
q=s.w
return(q===11||q===12?"("+r+")":r)+"?"}if(l===7)return"FutureOr<"+A.W(a.x,b)+">"
if(l===8){p=A.jb(a.x)
o=a.y
return o.length>0?p+("<"+A.fS(o,b)+">"):p}if(l===10)return A.j1(a,b)
if(l===11)return A.fK(a,b,null)
if(l===12)return A.fK(a.x,b,a.y)
if(l===13){n=a.x
m=b.length
n=m-1-n
if(!(n>=0&&n<m))return A.e(b,n)
return b[n]}return"?"},
jb(a){var s=A.h5(a)
if(s!=null)return s
return"minified:"+a},
ir(a,b){var s=a.tR[b]
while(typeof s=="string")s=a.tR[s]
return s},
iq(a,b){var s,r,q,p,o,n=a.eT,m=n[b]
if(m==null)return A.dU(a,b,!1)
else if(typeof m=="number"){s=m
r=A.bZ(a,5,"#")
q=A.dW(s)
for(p=0;p<s;++p)q[p]=r
o=A.bY(a,b,q)
n[b]=o
return o}else return m},
io(a,b){return A.fF(a.tR,b)},
im(a,b){return A.fF(a.eT,b)},
dU(a,b,c){var s,r=a.eC,q=r.get(b)
if(q!=null)return q
s=A.fE(a,null,b,!1)
r.set(b,s)
return s},
dV(a,b,c){var s,r,q=b.z
if(q==null)q=b.z=new Map()
s=q.get(c)
if(s!=null)return s
r=A.fE(a,b,c,!0)
q.set(c,r)
return r},
ip(a,b,c){var s,r,q,p=b.Q
if(p==null)p=b.Q=new Map()
s=c.as
r=p.get(s)
if(r!=null)return r
q=A.eL(a,b,c.w===9?c.y:[c])
p.set(s,q)
return q},
fE(a,b,c,d){return A.id(A.i7(a,b,c,d))},
as(a,b){b.a=A.iI
b.b=A.iJ
return b},
bZ(a,b,c){var s,r,q=a.eC.get(c)
if(q!=null)return q
s=new A.a4(null,null)
s.w=b
s.as=c
r=A.as(a,s)
a.eC.set(c,r)
return r},
fC(a,b,c){var s,r=b.as+"?",q=a.eC.get(r)
if(q!=null)return q
s=A.ik(a,b,r,c)
a.eC.set(r,s)
return s},
ik(a,b,c,d){var s,r,q
if(d){s=b.w
r=!0
if(!A.aS(b))if(!(b===t.P||b===t.u))if(s!==6)r=s===7&&A.be(b.x)
if(r)return b
else if(s===1)return t.P}q=new A.a4(null,null)
q.w=6
q.x=b
q.as=c
return A.as(a,q)},
fB(a,b,c){var s,r=b.as+"/",q=a.eC.get(r)
if(q!=null)return q
s=A.ii(a,b,r,c)
a.eC.set(r,s)
return s},
ii(a,b,c,d){var s,r
if(d){s=b.w
if(A.aS(b)||b===t.K)return b
else if(s===1)return A.bY(a,"R",[b])
else if(b===t.P||b===t.u)return t.bc}r=new A.a4(null,null)
r.w=7
r.x=b
r.as=c
return A.as(a,r)},
il(a,b){var s,r,q=""+b+"^",p=a.eC.get(q)
if(p!=null)return p
s=new A.a4(null,null)
s.w=13
s.x=b
s.as=q
r=A.as(a,s)
a.eC.set(q,r)
return r},
bX(a){var s,r,q,p=a.length
for(s="",r="",q=0;q<p;++q,r=",")s+=r+a[q].as
return s},
ih(a){var s,r,q,p,o,n=a.length
for(s="",r="",q=0;q<n;q+=3,r=","){p=a[q]
o=a[q+1]?"!":":"
s+=r+p+o+a[q+2].as}return s},
bY(a,b,c){var s,r,q,p=b
if(c.length>0)p+="<"+A.bX(c)+">"
s=a.eC.get(p)
if(s!=null)return s
r=new A.a4(null,null)
r.w=8
r.x=b
r.y=c
if(c.length>0)r.c=c[0]
r.as=p
q=A.as(a,r)
a.eC.set(p,q)
return q},
eL(a,b,c){var s,r,q,p,o,n
if(b.w===9){s=b.x
r=b.y.concat(c)}else{r=c
s=b}q=s.as+(";<"+A.bX(r)+">")
p=a.eC.get(q)
if(p!=null)return p
o=new A.a4(null,null)
o.w=9
o.x=s
o.y=r
o.as=q
n=A.as(a,o)
a.eC.set(q,n)
return n},
fD(a,b,c){var s,r,q="+"+(b+"("+A.bX(c)+")"),p=a.eC.get(q)
if(p!=null)return p
s=new A.a4(null,null)
s.w=10
s.x=b
s.y=c
s.as=q
r=A.as(a,s)
a.eC.set(q,r)
return r},
fA(a,b,c){var s,r,q,p,o,n=b.as,m=c.a,l=m.length,k=c.b,j=k.length,i=c.c,h=i.length,g="("+A.bX(m)
if(j>0){s=l>0?",":""
g+=s+"["+A.bX(k)+"]"}if(h>0){s=l>0?",":""
g+=s+"{"+A.ih(i)+"}"}r=n+(g+")")
q=a.eC.get(r)
if(q!=null)return q
p=new A.a4(null,null)
p.w=11
p.x=b
p.y=c
p.as=r
o=A.as(a,p)
a.eC.set(r,o)
return o},
eM(a,b,c,d){var s,r=b.as+("<"+A.bX(c)+">"),q=a.eC.get(r)
if(q!=null)return q
s=A.ij(a,b,c,r,d)
a.eC.set(r,s)
return s},
ij(a,b,c,d,e){var s,r,q,p,o,n,m,l
if(e){s=c.length
r=A.dW(s)
for(q=0,p=0;p<s;++p){o=c[p]
if(o.w===1){r[p]=o;++q}}if(q>0){n=A.aP(a,b,r,0)
m=A.bb(a,c,r,0)
return A.eM(a,n,m,c!==m)}}l=new A.a4(null,null)
l.w=12
l.x=b
l.y=c
l.as=d
return A.as(a,l)},
i7(a,b,c,d){return{u:a,e:b,r:c,s:[],p:0,n:d}},
id(a){var s,r,q,p,o,n,m,l=a.r,k=a.s
for(s=l.length,r=0;r<s;){q=l.charCodeAt(r)
if(q>=48&&q<=57)r=A.i9(r+1,q,l,k)
else if((((q|32)>>>0)-97&65535)<26||q===95||q===36||q===124)r=A.fx(a,r,l,k,!1)
else if(q===46)r=A.fx(a,r,l,k,!0)
else{++r
switch(q){case 44:break
case 58:k.push(!1)
break
case 33:k.push(!0)
break
case 59:k.push(A.aN(a.u,a.e,k.pop()))
break
case 94:k.push(A.il(a.u,k.pop()))
break
case 35:k.push(A.bZ(a.u,5,"#"))
break
case 64:k.push(A.bZ(a.u,2,"@"))
break
case 126:k.push(A.bZ(a.u,3,"~"))
break
case 60:k.push(a.p)
a.p=k.length
break
case 62:A.ib(a,k)
break
case 38:A.ia(a,k)
break
case 63:p=a.u
k.push(A.fC(p,A.aN(p,a.e,k.pop()),a.n))
break
case 47:p=a.u
k.push(A.fB(p,A.aN(p,a.e,k.pop()),a.n))
break
case 40:k.push(-3)
k.push(a.p)
a.p=k.length
break
case 41:A.i8(a,k)
break
case 91:k.push(a.p)
a.p=k.length
break
case 93:o=k.splice(a.p)
A.fy(a.u,a.e,o)
a.p=k.pop()
k.push(o)
k.push(-1)
break
case 123:k.push(a.p)
a.p=k.length
break
case 125:o=k.splice(a.p)
A.ie(a.u,a.e,o)
a.p=k.pop()
k.push(o)
k.push(-2)
break
case 43:n=l.indexOf("(",r)
k.push(l.substring(r,n))
k.push(-4)
k.push(a.p)
a.p=k.length
r=n+1
break
default:throw"Bad character "+q}}}m=k.pop()
return A.aN(a.u,a.e,m)},
i9(a,b,c,d){var s,r,q=b-48
for(s=c.length;a<s;++a){r=c.charCodeAt(a)
if(!(r>=48&&r<=57))break
q=q*10+(r-48)}d.push(q)
return a},
fx(a,b,c,d,e){var s,r,q,p,o,n,m=b+1
for(s=c.length;m<s;++m){r=c.charCodeAt(m)
if(r===46){if(e)break
e=!0}else{if(!((((r|32)>>>0)-97&65535)<26||r===95||r===36||r===124))q=r>=48&&r<=57
else q=!0
if(!q)break}}p=c.substring(b,m)
if(e){s=a.u
o=a.e
if(o.w===9)o=o.x
n=A.ir(s,o.x)[p]
if(n==null)A.Y('No "'+p+'" in "'+A.hV(o)+'"')
d.push(A.dV(s,o,n))}else d.push(p)
return m},
ib(a,b){var s,r=a.u,q=A.fw(a,b),p=b.pop()
if(typeof p=="string")b.push(A.bY(r,p,q))
else{s=A.aN(r,a.e,p)
switch(s.w){case 11:b.push(A.eM(r,s,q,a.n))
break
default:b.push(A.eL(r,s,q))
break}}},
i8(a,b){var s,r,q,p=a.u,o=b.pop(),n=null,m=null
if(typeof o=="number")switch(o){case-1:n=b.pop()
break
case-2:m=b.pop()
break
default:b.push(o)
break}else b.push(o)
s=A.fw(a,b)
o=b.pop()
switch(o){case-3:o=b.pop()
if(n==null)n=p.sEA
if(m==null)m=p.sEA
r=A.aN(p,a.e,o)
q=new A.cF()
q.a=s
q.b=n
q.c=m
b.push(A.fA(p,r,q))
return
case-4:b.push(A.fD(p,b.pop(),s))
return
default:throw A.d(A.c3("Unexpected state under `()`: "+A.c(o)))}},
ia(a,b){var s=b.pop()
if(0===s){b.push(A.bZ(a.u,1,"0&"))
return}if(1===s){b.push(A.bZ(a.u,4,"1&"))
return}throw A.d(A.c3("Unexpected extended operation "+A.c(s)))},
fw(a,b){var s=b.splice(a.p)
A.fy(a.u,a.e,s)
a.p=b.pop()
return s},
aN(a,b,c){if(typeof c=="string")return A.bY(a,c,a.sEA)
else if(typeof c=="number"){b.toString
return A.ic(a,b,c)}else return c},
fy(a,b,c){var s,r=c.length
for(s=0;s<r;++s)c[s]=A.aN(a,b,c[s])},
ie(a,b,c){var s,r=c.length
for(s=2;s<r;s+=3)c[s]=A.aN(a,b,c[s])},
ic(a,b,c){var s,r,q=b.w
if(q===9){if(c===0)return b.x
s=b.y
r=s.length
if(c<=r)return s[c-1]
c-=r
b=b.x
q=b.w}else if(c===0)return b
if(q!==8)throw A.d(A.c3("Indexed base must be an interface type"))
s=b.y
if(c<=s.length)return s[c-1]
throw A.d(A.c3("Bad index "+c+" for "+b.k(0)))},
jy(a,b,c){var s,r=b.d
if(r==null)r=b.d=new Map()
s=r.get(c)
if(s==null){s=A.C(a,b,null,c,null)
r.set(c,s)}return s},
C(a,b,c,d,e){var s,r,q,p,o,n,m,l,k,j,i
if(b===d)return!0
if(A.aS(d))return!0
s=b.w
if(s===4)return!0
if(A.aS(b))return!1
if(b.w===1)return!0
r=s===13
if(r)if(A.C(a,c[b.x],c,d,e))return!0
q=d.w
p=t.P
if(b===p||b===t.u){if(q===7)return A.C(a,b,c,d.x,e)
return d===p||d===t.u||q===6}if(d===t.K){if(s===7)return A.C(a,b.x,c,d,e)
return s!==6}if(s===7){if(!A.C(a,b.x,c,d,e))return!1
return A.C(a,A.eH(a,b),c,d,e)}if(s===6)return A.C(a,p,c,d,e)&&A.C(a,b.x,c,d,e)
if(q===7){if(A.C(a,b,c,d.x,e))return!0
return A.C(a,b,c,A.eH(a,d),e)}if(q===6)return A.C(a,b,c,p,e)||A.C(a,b,c,d.x,e)
if(r)return!1
p=s!==11
if((!p||s===12)&&d===t.Z)return!0
o=s===10
if(o&&d===t.cY)return!0
if(q===12){if(b===t.g)return!0
if(s!==12)return!1
n=b.y
m=d.y
l=n.length
if(l!==m.length)return!1
c=c==null?n:n.concat(c)
e=e==null?m:m.concat(e)
for(k=0;k<l;++k){j=n[k]
i=m[k]
if(!A.C(a,j,c,i,e)||!A.C(a,i,e,j,c))return!1}return A.fM(a,b.x,c,d.x,e)}if(q===11){if(b===t.g)return!0
if(p)return!1
return A.fM(a,b,c,d,e)}if(s===8){if(q!==8)return!1
return A.iP(a,b,c,d,e)}if(o&&q===10)return A.iU(a,b,c,d,e)
return!1},
fM(a3,a4,a5,a6,a7){var s,r,q,p,o,n,m,l,k,j,i,h,g,f,e,d,c,b,a,a0,a1,a2
if(!A.C(a3,a4.x,a5,a6.x,a7))return!1
s=a4.y
r=a6.y
q=s.a
p=r.a
o=q.length
n=p.length
if(o>n)return!1
m=n-o
l=s.b
k=r.b
j=l.length
i=k.length
if(o+j<n+i)return!1
for(h=0;h<o;++h){g=q[h]
if(!A.C(a3,p[h],a7,g,a5))return!1}for(h=0;h<m;++h){g=l[h]
if(!A.C(a3,p[o+h],a7,g,a5))return!1}for(h=0;h<i;++h){g=l[m+h]
if(!A.C(a3,k[h],a7,g,a5))return!1}f=s.c
e=r.c
d=f.length
c=e.length
for(b=0,a=0;a<c;a+=3){a0=e[a]
for(;;){if(b>=d)return!1
a1=f[b]
b+=3
if(a0<a1)return!1
a2=f[b-2]
if(a1<a0){if(a2)return!1
continue}g=e[a+1]
if(a2&&!g)return!1
g=f[b-1]
if(!A.C(a3,e[a+2],a7,g,a5))return!1
break}}while(b<d){if(f[b+1])return!1
b+=3}return!0},
iP(a,b,c,d,e){var s,r,q,p,o,n=b.x,m=d.x
while(n!==m){s=a.tR[n]
if(s==null)return!1
if(typeof s=="string"){n=s
continue}r=s[m]
if(r==null)return!1
q=r.length
p=q>0?new Array(q):v.typeUniverse.sEA
for(o=0;o<q;++o)p[o]=A.dV(a,b,r[o])
return A.fG(a,p,null,c,d.y,e)}return A.fG(a,b.y,null,c,d.y,e)},
fG(a,b,c,d,e,f){var s,r=b.length
for(s=0;s<r;++s)if(!A.C(a,b[s],d,e[s],f))return!1
return!0},
iU(a,b,c,d,e){var s,r=b.y,q=d.y,p=r.length
if(p!==q.length)return!1
if(b.x!==d.x)return!1
for(s=0;s<p;++s)if(!A.C(a,r[s],c,q[s],e))return!1
return!0},
be(a){var s=a.w,r=!0
if(!(a===t.P||a===t.u))if(!A.aS(a))if(s!==6)r=s===7&&A.be(a.x)
return r},
aS(a){var s=a.w
return s===2||s===3||s===4||s===5||a===t.X},
fF(a,b){var s,r,q=Object.keys(b),p=q.length
for(s=0;s<p;++s){r=q[s]
a[r]=b[r]}},
dW(a){return a>0?new Array(a):v.typeUniverse.sEA},
a4:function a4(a,b){var _=this
_.a=a
_.b=b
_.r=_.f=_.d=_.c=null
_.w=0
_.as=_.Q=_.z=_.y=_.x=null},
cF:function cF(){this.c=this.b=this.a=null},
dT:function dT(a){this.a=a},
cE:function cE(){},
bW:function bW(a){this.a=a},
hZ(){var s,r,q
if(self.scheduleImmediate!=null)return A.je()
if(self.MutationObserver!=null&&self.document!=null){s={}
r=self.document.createElement("div")
q=self.document.createElement("span")
s.a=null
new self.MutationObserver(A.c1(new A.dw(s),1)).observe(r,{childList:true})
return new A.dv(s,r,q)}else if(self.setImmediate!=null)return A.jf()
return A.jg()},
i_(a){self.scheduleImmediate(A.c1(new A.dx(t.M.a(a)),0))},
i0(a){self.setImmediate(A.c1(new A.dy(t.M.a(a)),0))},
i1(a){t.M.a(a)
A.ig(0,a)},
ig(a,b){var s=new A.dR()
s.bk(a,b)
return s},
I(a){return new A.cB(new A.B($.u,a.h("B<0>")),a.h("cB<0>"))},
H(a,b){a.$2(0,null)
b.b=!0
return b.a},
n(a,b){A.ix(a,b)},
G(a,b){b.aB(a)},
F(a,b){b.aC(A.N(a),A.av(a))},
ix(a,b){var s,r,q=new A.dZ(b),p=new A.e_(b)
if(a instanceof A.B)a.b1(q,p,t.z)
else{s=t.z
if(a instanceof A.B)a.ae(q,p,s)
else{r=new A.B($.u,t._)
r.a=8
r.c=a
r.b1(q,p,s)}}},
J(a){var s=function(b,c){return function(d,e){while(true){try{b(d,e)
break}catch(q){e=q
d=c}}}}(a,1),r=$.u
return r.az(r,t.bb.a(new A.e2(s)),t.H,t.S,t.z)},
cQ(a){var s
if(t.C.b(a)){s=a.gO()
if(s!=null)return s}return B.o},
iL(a,b){var s=$.u
if(s===B.l)return null
s.bt(s,a,b)
return null},
iM(a,b){if($.u!==B.l)A.iL(a,b)
if(b==null)if(t.C.b(a)){b=a.gO()
if(b==null){A.fj(a,B.o)
b=B.o}}else b=B.o
else if(t.C.b(a))A.fj(a,b)
return new A.Q(a,b)},
eI(a,b,c){var s,r,q,p,o,n={},m=n.a=a
for(s=t._;r=m.a,(r&4)!==0;m=a){a=s.a(m.c)
n.a=a}if(m===b){s=A.fn()
b.aj(new A.Q(new A.a3(!0,m,null,"Cannot complete a future with itself"),s))
return}q=b.a&1
s=m.a=r|q
if((s&24)===0){p=t.F.a(b.c)
b.a=b.a&1|4
b.c=m
m.b_(p)
return}if(!c)if(b.c==null)m=(s&16)===0||q!==0
else m=!1
else m=!0
if(m){p=b.R()
b.a0(n.a)
A.aM(b,p)
return}b.a^=2
o=b.b
o.S(o,new A.dG(n,b))},
aM(a,b){var s,r,q,p,o,n,m,l,k,j,i,h,g,f,e={},d=e.a=a
for(s=t.n,r=t.F;;){q={}
p=d.a
o=(p&16)===0
n=!o
if(b==null){if(n&&(p&1)===0){m=s.a(d.c)
d=d.b
d.P(d,m.a,m.b)}return}q.a=b
l=b.a
for(d=b;l!=null;d=l,l=k){d.a=null
A.aM(e.a,d)
q.a=l
k=l.a}j=e.a.c
q.b=n
q.c=j
if(o){p=d.c
p=(p&1)!==0||(p&15)===8}else p=!0
if(p){i=d.b.b
h=$.u
if(h!==i)$.u=i
else h=null
d=d.c
if((d&15)===8)new A.dK(q,e,n).$0()
else if(o){if((d&1)!==0)new A.dJ(q,j).$0()}else if((d&2)!==0)new A.dI(e,q).$0()
if(h!=null)$.u=h
d=q.c
if(d instanceof A.B){p=q.a.$ti
p=p.h("R<2>").b(d)||!p.y[1].b(d)}else p=!1
if(p){g=q.a.b
if((d.a&24)!==0){f=r.a(g.c)
g.c=null
b=g.a5(f)
g.a=d.a&30|g.a&1
g.c=d.c
e.a=d
continue}else A.eI(d,g,!0)
return}}g=q.a.b
f=r.a(g.c)
g.c=null
b=g.a5(f)
d=q.b
p=q.c
if(!d){g.$ti.c.a(p)
g.a=8
g.c=p}else{s.a(p)
g.a=g.a&1|16
g.c=p}e.a=g
d=g}},
j2(a,b){var s=t.Q
if(s.b(a))return b.az(b,s.a(a),t.z,t.K,t.l)
s=t.v
if(s.b(a))return b.a4(b,s.a(a),t.z,t.K)
throw A.d(A.eD(a,"onError",u.c))},
iZ(){var s,r
for(s=$.ba;s!=null;s=$.ba){$.c0=null
r=s.b
$.ba=r
if(r==null)$.c_=null
s.a.$0()}},
j7(){$.eP=!0
try{A.iZ()}finally{$.c0=null
$.eP=!1
if($.ba!=null)$.eZ().$1(A.fW())}},
fU(a){var s=new A.cC(a),r=$.c_
if(r==null){$.ba=$.c_=s
if(!$.eP)$.eZ().$1(A.fW())}else $.c_=r.b=s},
j4(a){var s,r,q,p=$.ba
if(p==null){A.fU(a)
$.c0=$.c_
return}s=new A.cC(a)
r=$.c0
if(r==null){s.b=p
$.ba=$.c0=s}else{q=r.b
s.b=q
$.c0=r.b=s
if(q==null)$.c_=s}},
h4(a){var s=$.u
if(B.l===s){A.eQ(B.l,a)
return}A.eQ(s,s.a3(s,a,t.H))
return},
jO(a,b){A.eS(a,"stream",t.K)
return new A.cH(b.h("cH<0>"))},
fT(a){return},
i6(a,b){if(b==null)b=A.ji()
if(t.aD.b(b))return a.az(a,t.Q.a(b),t.z,t.K,t.l)
if(t.bo.b(b))return a.a4(a,t.v.a(b),t.z,t.K)
throw A.d(A.a9("handleError callback must take either an Object (the error), or both an Object (the error) and a StackTrace.",null))},
j0(a,b){var s=$.u
s.P(s,a,b)},
j_(){},
j3(a,b){A.j4(new A.e1(a,b))},
eQ(a,b){if(B.l!==a)b=a.bJ(b,t.H)
A.fU(b)},
dw:function dw(a){this.a=a},
dv:function dv(a,b,c){this.a=a
this.b=b
this.c=c},
dx:function dx(a){this.a=a},
dy:function dy(a){this.a=a},
dR:function dR(){},
dS:function dS(a,b){this.a=a
this.b=b},
cB:function cB(a,b){this.a=a
this.b=!1
this.$ti=b},
dZ:function dZ(a){this.a=a},
e_:function e_(a){this.a=a},
e2:function e2(a){this.a=a},
Q:function Q(a,b){this.a=a
this.b=b},
b5:function b5(a,b){this.a=a
this.$ti=b},
aq:function aq(a,b,c,d,e){var _=this
_.ay=0
_.CW=_.ch=null
_.w=a
_.a=b
_.d=c
_.e=d
_.r=null
_.$ti=e},
aK:function aK(){},
bV:function bV(a,b,c){var _=this
_.a=a
_.b=b
_.c=0
_.e=_.d=null
_.$ti=c},
dQ:function dQ(a,b){this.a=a
this.b=b},
cD:function cD(){},
bI:function bI(a,b){this.a=a
this.$ti=b},
aL:function aL(a,b,c,d,e){var _=this
_.a=null
_.b=a
_.c=b
_.d=c
_.e=d
_.$ti=e},
B:function B(a,b){var _=this
_.a=0
_.b=a
_.c=null
_.$ti=b},
dD:function dD(a,b){this.a=a
this.b=b},
dH:function dH(a,b){this.a=a
this.b=b},
dG:function dG(a,b){this.a=a
this.b=b},
dF:function dF(a,b){this.a=a
this.b=b},
dE:function dE(a,b){this.a=a
this.b=b},
dK:function dK(a,b,c){this.a=a
this.b=b
this.c=c},
dL:function dL(a,b){this.a=a
this.b=b},
dM:function dM(a){this.a=a},
dJ:function dJ(a,b){this.a=a
this.b=b},
dI:function dI(a,b){this.a=a
this.b=b},
cC:function cC(a){this.a=a
this.b=null},
b3:function b3(){},
dl:function dl(a,b){this.a=a
this.b=b},
dm:function dm(a,b){this.a=a
this.b=b},
bJ:function bJ(){},
bK:function bK(){},
ag:function ag(){},
b9:function b9(){},
bM:function bM(){},
bL:function bL(a,b){this.b=a
this.a=null
this.$ti=b},
cG:function cG(a){var _=this
_.a=0
_.c=_.b=null
_.$ti=a},
dP:function dP(a,b){this.a=a
this.b=b},
b7:function b7(a,b){var _=this
_.a=1
_.b=a
_.c=null
_.$ti=b},
cH:function cH(a){this.$ti=a},
dt:function dt(){},
du:function du(a,b,c){this.a=a
this.b=b
this.c=c},
e1:function e1(a,b){this.a=a
this.b=b},
fv(a,b){var s=a[b]
return s===a?null:s},
eK(a,b,c){if(c==null)a[b]=a
else a[b]=c},
eJ(){var s=Object.create(null)
A.eK(s,"<non-identifier-key>",s)
delete s["<non-identifier-key>"]
return s},
k(a,b,c){return b.h("@<0>").l(c).h("fa<1,2>").a(A.jn(a,new A.aE(b.h("@<0>").l(c).h("aE<1,2>"))))},
br(a,b){return new A.aE(a.h("@<0>").l(b).h("aE<1,2>"))},
fe(a){var s,r
if(A.eV(a))return"{...}"
s=new A.cw("")
try{r={}
B.d.t($.X,a)
s.a+="{"
r.a=!0
a.aE(0,new A.df(r,s))
s.a+="}"}finally{if(0>=$.X.length)return A.e($.X,-1)
$.X.pop()}r=s.a
return r.charCodeAt(0)==0?r:r},
bN:function bN(){},
b8:function b8(a){var _=this
_.a=0
_.e=_.d=_.c=_.b=null
_.$ti=a},
bO:function bO(a,b){this.a=a
this.$ti=b},
bP:function bP(a,b,c){var _=this
_.a=a
_.b=b
_.c=0
_.d=null
_.$ti=c},
v:function v(){},
aH:function aH(){},
df:function df(a,b){this.a=a
this.b=b},
i5(a,b,c,d,e,f,g,a0){var s,r,q,p,o,n,m,l,k,j,i=a0>>>2,h=3-(a0&3)
for(s=b.length,r=a.length,q=f.$flags|0,p=c,o=0;p<d;++p){if(!(p<s))return A.e(b,p)
n=b[p]
o|=n
i=(i<<8|n)&16777215;--h
if(h===0){m=g+1
l=i>>>18&63
if(!(l<r))return A.e(a,l)
q&2&&A.a1(f)
k=f.length
if(!(g<k))return A.e(f,g)
f[g]=a.charCodeAt(l)
g=m+1
l=i>>>12&63
if(!(l<r))return A.e(a,l)
if(!(m<k))return A.e(f,m)
f[m]=a.charCodeAt(l)
m=g+1
l=i>>>6&63
if(!(l<r))return A.e(a,l)
if(!(g<k))return A.e(f,g)
f[g]=a.charCodeAt(l)
g=m+1
l=i&63
if(!(l<r))return A.e(a,l)
if(!(m<k))return A.e(f,m)
f[m]=a.charCodeAt(l)
i=0
h=3}}if(o>=0&&o<=255){if(h<3){m=g+1
j=m+1
if(3-h===1){s=i>>>2&63
if(!(s<r))return A.e(a,s)
q&2&&A.a1(f)
q=f.length
if(!(g<q))return A.e(f,g)
f[g]=a.charCodeAt(s)
s=i<<4&63
if(!(s<r))return A.e(a,s)
if(!(m<q))return A.e(f,m)
f[m]=a.charCodeAt(s)
g=j+1
if(!(j<q))return A.e(f,j)
f[j]=61
if(!(g<q))return A.e(f,g)
f[g]=61}else{s=i>>>10&63
if(!(s<r))return A.e(a,s)
q&2&&A.a1(f)
q=f.length
if(!(g<q))return A.e(f,g)
f[g]=a.charCodeAt(s)
s=i>>>4&63
if(!(s<r))return A.e(a,s)
if(!(m<q))return A.e(f,m)
f[m]=a.charCodeAt(s)
g=j+1
s=i<<2&63
if(!(s<r))return A.e(a,s)
if(!(j<q))return A.e(f,j)
f[j]=a.charCodeAt(s)
if(!(g<q))return A.e(f,g)
f[g]=61}return 0}return(i<<2|3-h)>>>0}for(p=c;p<d;){if(!(p<s))return A.e(b,p)
n=b[p]
if(n>255)break;++p}if(!(p<s))return A.e(b,p)
throw A.d(A.eD(b,"Not a byte value at index "+p+": 0x"+B.h.c5(b[p],16),null))},
i4(a,b,c,d,a0,a1){var s,r,q,p,o,n,m,l,k,j,i="Invalid encoding before padding",h="Invalid character",g=B.h.a8(a1,2),f=a1&3,e=$.hj()
for(s=a.length,r=e.length,q=d.$flags|0,p=b,o=0;p<c;++p){if(!(p<s))return A.e(a,p)
n=a.charCodeAt(p)
o|=n
m=n&127
if(!(m<r))return A.e(e,m)
l=e[m]
if(l>=0){g=(g<<6|l)&16777215
f=f+1&3
if(f===0){k=a0+1
q&2&&A.a1(d)
m=d.length
if(!(a0<m))return A.e(d,a0)
d[a0]=g>>>16&255
a0=k+1
if(!(k<m))return A.e(d,k)
d[k]=g>>>8&255
k=a0+1
if(!(a0<m))return A.e(d,a0)
d[a0]=g&255
a0=k
g=0}continue}else if(l===-1&&f>1){if(o>127)break
if(f===3){if((g&3)!==0)throw A.d(A.aY(i,a,p))
k=a0+1
q&2&&A.a1(d)
s=d.length
if(!(a0<s))return A.e(d,a0)
d[a0]=g>>>10
if(!(k<s))return A.e(d,k)
d[k]=g>>>2}else{if((g&15)!==0)throw A.d(A.aY(i,a,p))
q&2&&A.a1(d)
if(!(a0<d.length))return A.e(d,a0)
d[a0]=g>>>4}j=(3-f)*3
if(n===37)j+=2
return A.ft(a,p+1,c,-j-1)}throw A.d(A.aY(h,a,p))}if(o>=0&&o<=127)return(g<<2|f)>>>0
for(p=b;p<c;++p){if(!(p<s))return A.e(a,p)
if(a.charCodeAt(p)>127)break}throw A.d(A.aY(h,a,p))},
i2(a,b,c,d){var s=A.i3(a,b,c),r=(d&3)+(s-b),q=B.h.a8(r,2)*3,p=r&3
if(p!==0&&s<c)q+=p-1
if(q>0)return new Uint8Array(q)
return $.hi()},
i3(a,b,c){var s,r=a.length,q=c,p=q,o=0
for(;;){if(!(p>b&&o<2))break
A:{--p
if(!(p>=0&&p<r))return A.e(a,p)
s=a.charCodeAt(p)
if(s===61){++o
q=p
break A}if((s|32)===100){if(p===b)break;--p
if(!(p>=0&&p<r))return A.e(a,p)
s=a.charCodeAt(p)}if(s===51){if(p===b)break;--p
if(!(p>=0&&p<r))return A.e(a,p)
s=a.charCodeAt(p)}if(s===37){++o
q=p
break A}break}}return q},
ft(a,b,c,d){var s,r,q
if(b===c)return d
s=-d-1
for(r=a.length;s>0;){if(!(b<r))return A.e(a,b)
q=a.charCodeAt(b)
if(s===3){if(q===61){s-=3;++b
break}if(q===37){--s;++b
if(b===c)break
if(!(b<r))return A.e(a,b)
q=a.charCodeAt(b)}else break}if((s>3?s-3:s)===2){if(q!==51)break;++b;--s
if(b===c)break
if(!(b<r))return A.e(a,b)
q=a.charCodeAt(b)}if((q|32)!==100)break;++b;--s
if(b===c)break}if(b!==c)throw A.d(A.aY("Invalid padding character",a,b))
return-s-1},
c4:function c4(){},
cS:function cS(){},
dA:function dA(a){this.a=0
this.b=a},
cR:function cR(){},
dz:function dz(){this.a=0},
ay:function ay(){},
c8:function c8(){},
hy(a,b){a=A.D(a,new Error())
if(a==null)a=A.P(a)
a.stack=b.k(0)
throw a},
fc(a,b,c,d){var s,r=c?J.hD(a,d):J.hC(a,d)
if(a!==0&&b!=null)for(s=0;s<r.length;++s)r[s]=b
return r},
fb(a,b){var s,r=A.M([],b.h("A<0>"))
for(s=J.cP(a);s.p();)B.d.t(r,s.gn())
return r},
hW(a){var s
A.fk(0,"start")
s=A.hX(a,0,null)
return s},
hX(a,b,c){var s=a.length
if(b>=s)return""
return A.hT(a,b,s)},
fp(a,b,c){var s=J.cP(b)
if(!s.p())return a
if(c.length===0){do a+=A.c(s.gn())
while(s.p())}else{a+=A.c(s.gn())
while(s.p())a=a+c+A.c(s.gn())}return a},
fn(){return A.av(new Error())},
hx(a){var s=Math.abs(a),r=a<0?"-":""
if(s>=1000)return""+a
if(s>=100)return r+"0"+s
if(s>=10)return r+"00"+s
return r+"000"+s},
f8(a){if(a>=100)return""+a
if(a>=10)return"0"+a
return"00"+a},
ca(a){if(a>=10)return""+a
return"0"+a},
cV(a){if(typeof a=="number"||A.e0(a)||a==null)return J.Z(a)
if(typeof a=="string")return JSON.stringify(a)
return A.hS(a)},
hz(a,b){A.eS(a,"error",t.K)
A.eS(b,"stackTrace",t.l)
A.hy(a,b)},
c3(a){return new A.c2(a)},
a9(a,b){return new A.a3(!1,null,b,a)},
eD(a,b,c){return new A.a3(!0,a,b,c)},
hU(a,b){return new A.b2(null,null,!0,a,b,"Value not in range")},
ad(a,b,c,d,e){return new A.b2(b,c,!0,a,d,"Invalid value")},
fl(a,b,c){if(0>a||a>c)throw A.d(A.ad(a,0,c,"start",null))
if(b!=null){if(a>b||b>c)throw A.d(A.ad(b,a,c,"end",null))
return b}return c},
fk(a,b){if(a<0)throw A.d(A.ad(a,0,null,b,null))
return a},
f9(a,b,c,d){return new A.cb(b,!0,a,d,"Index out of range")},
bG(a){return new A.bF(a)},
fs(a){return new A.cz(a)},
dk(a){return new A.aI(a)},
aX(a){return new A.c7(a)},
a6(a){return new A.dC(a)},
aY(a,b,c){return new A.cY(a,b,c)},
hB(a,b,c){var s,r
if(A.eV(a)){if(b==="("&&c===")")return"(...)"
return b+"..."+c}s=A.M([],t.s)
B.d.t($.X,a)
try{A.iY(a,s)}finally{if(0>=$.X.length)return A.e($.X,-1)
$.X.pop()}r=A.fp(b,t.R.a(s),", ")+c
return r.charCodeAt(0)==0?r:r},
d9(a,b,c){var s,r
if(A.eV(a))return b+"..."+c
s=new A.cw(b)
B.d.t($.X,a)
try{r=s
r.a=A.fp(r.a,a,", ")}finally{if(0>=$.X.length)return A.e($.X,-1)
$.X.pop()}s.a+=c
r=s.a
return r.charCodeAt(0)==0?r:r},
iY(a,b){var s,r,q,p,o,n,m,l=a.gA(a),k=0,j=0
for(;;){if(!(k<80||j<3))break
if(!l.p())return
s=A.c(l.gn())
B.d.t(b,s)
k+=s.length+2;++j}if(!l.p()){if(j<=5)return
if(0>=b.length)return A.e(b,-1)
r=b.pop()
if(0>=b.length)return A.e(b,-1)
q=b.pop()}else{p=l.gn();++j
if(!l.p()){if(j<=4){B.d.t(b,A.c(p))
return}r=A.c(p)
if(0>=b.length)return A.e(b,-1)
q=b.pop()
k+=r.length+2}else{o=l.gn();++j
for(;l.p();p=o,o=n){n=l.gn();++j
if(j>100){for(;;){if(!(k>75&&j>3))break
if(0>=b.length)return A.e(b,-1)
k-=b.pop().length+2;--j}B.d.t(b,"...")
return}}q=A.c(p)
r=A.c(o)
k+=r.length+q.length+4}}if(j>b.length+2){k+=5
m="..."}else m=null
for(;;){if(!(k>80&&b.length>3))break
if(0>=b.length)return A.e(b,-1)
k-=b.pop().length+2
if(m==null){k+=5
m="..."}}if(m!=null)B.d.t(b,m)
B.d.t(b,q)
B.d.t(b,r)},
hJ(a,b){var s=B.h.gu(a)
b=B.h.gu(b)
b=A.hY(A.fq(A.fq($.hk(),s),b))
return b},
c9:function c9(a,b,c){this.a=a
this.b=b
this.c=c},
dB:function dB(){},
x:function x(){},
c2:function c2(a){this.a=a},
ae:function ae(){},
a3:function a3(a,b,c,d){var _=this
_.a=a
_.b=b
_.c=c
_.d=d},
b2:function b2(a,b,c,d,e,f){var _=this
_.e=a
_.f=b
_.a=c
_.b=d
_.c=e
_.d=f},
cb:function cb(a,b,c,d,e){var _=this
_.f=a
_.a=b
_.b=c
_.c=d
_.d=e},
bF:function bF(a){this.a=a},
cz:function cz(a){this.a=a},
aI:function aI(a){this.a=a},
c7:function c7(a){this.a=a},
cq:function cq(){},
bD:function bD(){},
dC:function dC(a){this.a=a},
cY:function cY(a,b,c){this.a=a
this.b=b
this.c=c},
f:function f(){},
z:function z(){},
j:function j(){},
cI:function cI(){},
cw:function cw(a){this.a=a},
iB(a,b){var s,r,q
if(t.w.b(a))return a
s=t.g.a(v.G.Error)
r=A.c(a)
r=A.jj(s,["Wrapped Dart error thrown from converted Future. See 'error'and 'stack' properties.\n"+r],t.m)
if(t.e.b(a))A.Y("Attempting to box non-Dart object.")
q={}
q[$.hl()]=a
r.error=q
r.stack=b.k(0)
return r},
hA(a,b){return A.b(new v.G.Promise(A.fL(new A.d5(a))))},
dg:function dg(a){this.a=a},
d5:function d5(a){this.a=a},
d3:function d3(a){this.a=a},
d4:function d4(a){this.a=a},
eN(a){var s
if(typeof a=="function")throw A.d(A.a9("Attempting to rewrap a JS function.",null))
s=function(b,c){return function(d){return b(c,d,arguments.length)}}(A.iy,a)
s[$.ey()]=a
return s},
fL(a){var s
if(typeof a=="function")throw A.d(A.a9("Attempting to rewrap a JS function.",null))
s=function(b,c){return function(d,e){return b(c,d,e,arguments.length)}}(A.iz,a)
s[$.ey()]=a
return s},
iy(a,b,c){t.Z.a(a)
if(A.r(c)>=1)return a.$1(b)
return a.$0()},
iz(a,b,c,d){t.Z.a(a)
A.r(d)
if(d>=2)return a.$2(b,c)
if(d===1)return a.$1(b)
return a.$0()},
fR(a){return a==null||A.e0(a)||typeof a=="number"||typeof a=="string"||t.U.b(a)||t.p.b(a)||t.ca.b(a)||t.O.b(a)||t.c0.b(a)||t.k.b(a)||t.bk.b(a)||t.G.b(a)||t.r.b(a)||t.J.b(a)||t.V.b(a)},
i(a){if(A.fR(a))return a
return new A.eg(new A.b8(t.A)).$1(a)},
eR(a,b,c,d){return d.a(a[b].apply(a,c))},
jj(a,b,c){var s,r
if(b==null)return c.a(new a())
if(b instanceof Array)switch(b.length){case 0:return c.a(new a())
case 1:return c.a(new a(b[0]))
case 2:return c.a(new a(b[0],b[1]))
case 3:return c.a(new a(b[0],b[1],b[2]))
case 4:return c.a(new a(b[0],b[1],b[2],b[3]))}s=[null]
B.d.b2(s,b)
r=a.bind.apply(a,s)
String(r)
return c.a(new r())},
aj(a,b){var s=new A.B($.u,b.h("B<0>")),r=new A.bI(s,b.h("bI<0>"))
a.then(A.c1(new A.eu(r,b),1),A.c1(new A.ev(r),1))
return s},
fQ(a){return a==null||typeof a==="boolean"||typeof a==="number"||typeof a==="string"||a instanceof Int8Array||a instanceof Uint8Array||a instanceof Uint8ClampedArray||a instanceof Int16Array||a instanceof Uint16Array||a instanceof Int32Array||a instanceof Uint32Array||a instanceof Float32Array||a instanceof Float64Array||a instanceof ArrayBuffer||a instanceof DataView},
fY(a){if(A.fQ(a))return a
return new A.e3(new A.b8(t.A)).$1(a)},
eg:function eg(a){this.a=a},
eu:function eu(a,b){this.a=a
this.b=b},
ev:function ev(a){this.a=a},
e3:function e3(a){this.a=a},
dN:function dN(a){this.a=a},
bk:function bk(a,b,c){this.a=a
this.b=b
this.c=c},
az:function az(a,b,c,d){var _=this
_.a=-1
_.b=a
_.c=b
_.d=c
_.f=d},
cT:function cT(a,b,c,d,e,f){var _=this
_.a=a
_.b=b
_.c=c
_.d=d
_.e=e
_.f=f},
cU:function cU(a,b,c,d){var _=this
_.a=a
_.b=b
_.c=c
_.d=d},
jo(a){var s,r,q,p,o=A.M([],t.t),n=a.length,m=n-2
for(s=0,r=0;r<m;s=r){for(;;){if(r<m){if(!(r>=0))return A.e(a,r)
q=!(a[r]===0&&a[r+1]===0&&a[r+2]===1)}else q=!1
if(!q)break;++r}if(r>=m)r=n
p=r
for(;;){if(p>s){q=p-1
if(!(q>=0))return A.e(a,q)
q=a[q]===0}else q=!1
if(!q)break;--p}if(s===0){if(p!==s)throw A.d(A.a6("byte stream contains leading data"))}else B.d.t(o,s)
r+=3}return o},
a5:function a5(a,b){this.a=a
this.b=b},
d2:function d2(a,b,c,d){var _=this
_.a=a
_.b=b
_.c=c
_.d=d},
am:function am(a,b,c,d,e,f,g){var _=this
_.a=a
_.b=b
_.c=c
_.d=null
_.e=d
_.f=$
_.r=!1
_.w=e
_.x=0
_.y=f
_.z=g},
d1:function d1(a,b){this.a=a
this.b=b},
d0:function d0(){},
cZ:function cZ(a,b,c,d,e,f,g){var _=this
_.a=a
_.b=b
_.c=c
_.d=d
_.e=e
_.f=f
_.r=g},
d_:function d_(a,b,c,d){var _=this
_.a=a
_.b=b
_.c=c
_.d=d},
js(a){switch(a){case 0:return B.q
case 1:return B.Q
default:return B.q}},
fg(a,b,c){var s=new A.cr(a,c,b),r=a.f
if(r<=0||r>255)A.Y(A.a6("Invalid key ring size"))
s.b=t.bG.a(A.fc(r,null,!1,t.aF))
return s},
ch:function ch(a,b){this.a=a
this.b=b},
db:function db(a,b,c,d,e,f,g,h){var _=this
_.a=a
_.b=b
_.c=c
_.d=d
_.e=e
_.f=f
_.r=g
_.w=h},
ci:function ci(a,b,c,d){var _=this
_.a=a
_.c=b
_.d=c
_.e=null
_.f=d},
b_:function b_(a,b){this.a=a
this.b=b},
cr:function cr(a,b,c){var _=this
_.a=0
_.b=$
_.c=!1
_.d=a
_.e=b
_.f=c
_.r=0},
dj:function dj(){var _=this
_.a=0
_.b=null
_.d=_.c=0},
h1(a,b,c){var s,r,q=null,p=A.aB($.aU,new A.eb(b),t.j)
if(p==null){$.w().j(B.f,"creating new cryptor for "+a+", trackId "+b,q,q)
s=A.b(v.G.self)
r=t.S
p=new A.am(A.br(r,r),a,b,c.G(a),B.m,s,new A.dj())
B.d.t($.aU,p)}else if(a!==p.b){s=c.G(a)
if(p.w!==B.i){$.w().j(B.f,"setParticipantId: lastError != CryptorError.kOk, reset state to kNew",q,q)
p.w=B.m}p.b=a
p.e=s
p.z.bc()}return p},
h_(a,b,c){var s,r=A.aB($.eY,new A.e5(b),t.D)
if(r==null){$.w().j(B.f,"creating new cryptor for "+a+", dataCryptorId "+b,null,null)
s=A.b(v.G.self)
r=new A.az(a,b,c.G(a),s)
B.d.t($.eY,r)}else if(a!==r.b){s=c.G(a)
r.b=a
r.d=s}return r},
jG(a){var s=A.aB($.aU,new A.ew(a),t.j)
if(s!=null)s.b=null},
jH(a){var s=A.aB($.eY,new A.ex(a),t.D)
if(s!=null)s.b=null},
eW(){var s=0,r=A.I(t.H),q,p
var $async$eW=A.J(function(a,b){if(a===1)return A.F(b,r)
for(;;)switch(s){case 0:p=$.cM()
if(p.b!=null)A.Y(A.bG('Please set "hierarchicalLoggingEnabled" to true if you want to change the level on a non-root logger.'))
J.f_(p.c,B.c)
p.c=B.c
p.aY().bY(new A.eo())
p=$.w()
p.j(B.f,"Worker created",null,null)
q=v.G
if("RTCTransformEvent" in A.b(q.self)){p.j(B.f,"setup RTCTransformEvent event handler",null,null)
A.b(q.self).onrtctransform=A.eN(new A.ep())}A.b(q.self).onmessage=A.eN(new A.eq(new A.er()))
return A.G(null,r)}})
return A.H($async$eW,r)},
eb:function eb(a){this.a=a},
e5:function e5(a){this.a=a},
ew:function ew(a){this.a=a},
ex:function ex(a){this.a=a},
eo:function eo(){},
ep:function ep(){},
er:function er(){},
eh:function eh(a){this.a=a},
ei:function ei(a){this.a=a},
ej:function ej(a){this.a=a},
ek:function ek(a){this.a=a},
el:function el(a){this.a=a},
em:function em(a){this.a=a},
eq:function eq(a){this.a=a},
ao:function ao(a,b){this.a=a
this.b=b},
aG:function aG(a,b,c){this.a=a
this.b=b
this.d=c},
dd(a){return $.hG.c_(a,new A.de(a))},
b0:function b0(a,b,c){var _=this
_.a=a
_.b=b
_.c=null
_.d=c
_.f=null},
de:function de(a){this.a=a},
ak:function ak(a,b){this.a=a
this.b=b},
jA(){A.b(v.G.self).addEventListener("rtctransform",A.eN(new A.en()))
A.eW()},
en:function en(){},
h5(a){return v.mangledGlobalNames[a]},
jC(a){if(typeof dartPrint=="function"){dartPrint(a)
return}if(typeof console=="object"&&typeof console.log!="undefined"){console.log(a)
return}if(typeof print=="function"){print(a)
return}throw"Unable to print message: "+String(a)},
jE(a){throw A.D(new A.bo("Field '"+a+"' has been assigned during initialization."),new Error())},
ax(){throw A.D(A.hF(""),new Error())},
aB(a,b,c){var s,r,q
for(s=a.length,r=0;r<a.length;a.length===s||(0,A.bf)(a),++r){q=a[r]
if(b.$1(q))return q}return null},
fZ(a,b){switch(a){case"HKDF":return A.k(["name","HKDF","salt",b,"hash","SHA-256","info",new Uint8Array(128)],t.N,t.z)
case"PBKDF2":return A.k(["name","PBKDF2","salt",b,"hash","SHA-256","iterations",1e5],t.N,t.z)
default:throw A.d(A.a6("algorithm "+a+" is currently unsupported"))}}},B={}
var w=[A,J,B]
var $={}
A.eF.prototype={}
J.p.prototype={
F(a,b){return a===b},
gu(a){return A.bB(a)},
k(a){return"Instance of '"+A.ct(a)+"'"},
gq(a){return A.au(A.eO(this))}}
J.cd.prototype={
k(a){return String(a)},
gu(a){return a?519018:218159},
gq(a){return A.au(t.y)},
$iq:1,
$ia0:1}
J.bn.prototype={
F(a,b){return null==b},
k(a){return"null"},
gu(a){return 0},
$iq:1,
$iz:1}
J.y.prototype={$il:1}
J.an.prototype={
gu(a){return 0},
gq(a){return B.Y},
k(a){return String(a)}}
J.cs.prototype={}
J.bE.prototype={}
J.S.prototype={
k(a){var s=a[$.h7()]
if(s==null)s=a[$.ey()]
if(s==null)return this.bh(a)
return"JavaScript function for "+J.Z(s)},
$iaA:1}
J.aC.prototype={
gu(a){return 0},
k(a){return String(a)}}
J.aD.prototype={
gu(a){return 0},
k(a){return String(a)}}
J.A.prototype={
t(a,b){A.ah(a).c.a(b)
a.$flags&1&&A.a1(a,29)
a.push(b)},
b2(a,b){var s
A.ah(a).h("f<1>").a(b)
a.$flags&1&&A.a1(a,"addAll",2)
if(Array.isArray(b)){this.bl(a,b)
return}for(s=J.cP(b);s.p();)a.push(s.gn())},
bl(a,b){var s,r
t.q.a(b)
s=b.length
if(s===0)return
if(a===b)throw A.d(A.aX(a))
for(r=0;r<s;++r)a.push(b[r])},
X(a,b,c){var s=A.ah(a)
return new A.ac(a,s.l(c).h("1(2)").a(b),s.h("@<1>").l(c).h("ac<1,2>"))},
V(a,b){if(!(b>=0&&b<a.length))return A.e(a,b)
return a[b]},
k(a){return A.d9(a,"[","]")},
gA(a){return new J.bh(a,a.length,A.ah(a).h("bh<1>"))},
gu(a){return A.bB(a)},
gm(a){return a.length},
i(a,b){A.r(b)
if(!(b>=0&&b<a.length))throw A.d(A.cL(a,b))
return a[b]},
v(a,b,c){A.ah(a).c.a(c)
a.$flags&2&&A.a1(a)
if(!(b>=0&&b<a.length))throw A.d(A.cL(a,b))
a[b]=c},
gq(a){return A.au(A.ah(a))},
$im:1,
$if:1,
$it:1}
J.cc.prototype={
c6(a){var s,r,q
if(!Array.isArray(a))return null
s=a.$flags|0
if((s&4)!==0)r="const, "
else if((s&2)!==0)r="unmodifiable, "
else r=(s&1)!==0?"fixed, ":""
q="Instance of '"+A.ct(a)+"'"
if(r==="")return q
return q+" ("+r+"length: "+a.length+")"}}
J.da.prototype={}
J.bh.prototype={
gn(){var s=this.d
return s==null?this.$ti.c.a(s):s},
p(){var s,r=this,q=r.a,p=q.length
if(r.b!==p){q=A.bf(q)
throw A.d(q)}s=r.c
if(s>=p){r.d=null
return!1}r.d=q[s]
r.c=s+1
return!0},
$ia7:1}
J.cf.prototype={
c4(a){var s
if(a>=-2147483648&&a<=2147483647)return a|0
if(isFinite(a)){s=a<0?Math.ceil(a):Math.floor(a)
return s+0}throw A.d(A.bG(""+a+".toInt()"))},
c5(a,b){var s,r,q,p,o
if(b<2||b>36)throw A.d(A.ad(b,2,36,"radix",null))
s=a.toString(b)
r=s.length
q=r-1
if(!(q>=0))return A.e(s,q)
if(s.charCodeAt(q)!==41)return s
p=/^([\da-z]+)(?:\.([\da-z]+))?\(e\+(\d+)\)$/.exec(s)
if(p==null)A.Y(A.bG("Unexpected toString result: "+s))
r=p.length
if(1>=r)return A.e(p,1)
s=p[1]
if(3>=r)return A.e(p,3)
o=+p[3]
r=p[2]
if(r!=null){s+=r
o-=r.length}return s+B.j.aK("0",o)},
k(a){if(a===0&&1/a<0)return"-0.0"
else return""+a},
gu(a){var s,r,q,p,o=a|0
if(a===o)return o&536870911
s=Math.abs(a)
r=Math.log(s)/0.6931471805599453|0
q=Math.pow(2,r)
p=s<1?s/q:q/s
return((p*9007199254740992|0)+(p*3542243181176521|0))*599197+r*1259&536870911},
af(a,b){var s=a%b
if(s===0)return 0
if(s>0)return s
return s+b},
bG(a,b){return(a|0)===a?a/b|0:this.bH(a,b)},
bH(a,b){var s=a/b
if(s>=-2147483648&&s<=2147483647)return s|0
if(s>0){if(s!==1/0)return Math.floor(s)}else if(s>-1/0)return Math.ceil(s)
throw A.d(A.bG("Result of truncating division is "+A.c(s)+": "+A.c(a)+" ~/ "+b))},
a8(a,b){var s
if(a>0)s=this.bE(a,b)
else{s=b>31?31:b
s=a>>s>>>0}return s},
bE(a,b){return b>31?0:a>>>b},
gq(a){return A.au(t.o)},
$io:1,
$iaT:1}
J.bm.prototype={
gq(a){return A.au(t.S)},
$iq:1,
$ia:1}
J.ce.prototype={
gq(a){return A.au(t.i)},
$iq:1}
J.aZ.prototype={
bS(a,b){var s=b.length,r=a.length
if(s>r)return!1
return b===this.aO(a,r-s)},
bg(a,b){var s=b.length
if(s>a.length)return!1
return b===a.substring(0,s)},
a_(a,b,c){return a.substring(b,A.fl(b,c,a.length))},
aO(a,b){return this.a_(a,b,null)},
aK(a,b){var s,r
if(0>=b)return""
if(b===1||a.length===0)return a
if(b!==b>>>0)throw A.d(B.L)
for(s=a,r="";;){if((b&1)===1)r=s+r
b=b>>>1
if(b===0)break
s+=s}return r},
bW(a,b){var s=a.length,r=b.length
if(s+r>s)s-=r
return a.lastIndexOf(b,s)},
k(a){return a},
gu(a){var s,r,q
for(s=a.length,r=0,q=0;q<s;++q){r=r+a.charCodeAt(q)&536870911
r=r+((r&524287)<<10)&536870911
r^=r>>6}r=r+((r&67108863)<<3)&536870911
r^=r>>11
return r+((r&16383)<<15)&536870911},
gq(a){return A.au(t.N)},
gm(a){return a.length},
i(a,b){A.r(b)
if(!(b.c8(0,0)&&b.c9(0,a.length)))throw A.d(A.cL(a,b))
return a[b]},
$iq:1,
$ifh:1,
$ia8:1}
A.b6.prototype={
t(a,b){var s,r,q,p,o,n,m,l=this
t.L.a(b)
s=b.length
if(s===0)return
r=l.a+s
q=l.b
p=q.length
if(p<r){o=r*2
if(o<1024)o=1024
else{n=o-1
n|=B.h.a8(n,1)
n|=n>>>2
n|=n>>>4
n|=n>>>8
o=((n|n>>>16)>>>0)+1}m=new Uint8Array(o)
B.e.aM(m,0,p,q)
l.b=m
q=m}B.e.aM(q,l.a,r,b)
l.a=r},
aH(){var s=this
if(s.a===0)return $.cN()
return new Uint8Array(A.at(J.f2(B.e.gH(s.b),s.b.byteOffset,s.a)))},
gm(a){return this.a},
$ihr:1}
A.bo.prototype={
k(a){return"LateInitializationError: "+this.a}}
A.di.prototype={}
A.m.prototype={}
A.aa.prototype={
gA(a){var s=this
return new A.aF(s,s.gm(s),A.L(s).h("aF<aa.E>"))},
X(a,b,c){var s=A.L(this)
return new A.ac(this,s.l(c).h("1(aa.E)").a(b),s.h("@<aa.E>").l(c).h("ac<1,2>"))}}
A.aF.prototype={
gn(){var s=this.d
return s==null?this.$ti.c.a(s):s},
p(){var s,r=this,q=r.a,p=J.e6(q),o=p.gm(q)
if(r.b!==o)throw A.d(A.aX(q))
s=r.c
if(s>=o){r.d=null
return!1}r.d=p.V(q,s);++r.c
return!0},
$ia7:1}
A.ab.prototype={
gA(a){var s=this.a
return new A.bt(s.gA(s),this.b,A.L(this).h("bt<1,2>"))},
gm(a){var s=this.a
return s.gm(s)}}
A.bj.prototype={$im:1}
A.bt.prototype={
p(){var s=this,r=s.b
if(r.p()){s.a=s.c.$1(r.gn())
return!0}s.a=null
return!1},
gn(){var s=this.a
return s==null?this.$ti.y[1].a(s):s},
$ia7:1}
A.ac.prototype={
gm(a){return J.aV(this.a)},
V(a,b){return this.b.$1(J.hn(this.a,b))}}
A.aJ.prototype={
gA(a){return new A.bH(J.cP(this.a),this.b,this.$ti.h("bH<1>"))},
X(a,b,c){var s=this.$ti
return new A.ab(this,s.l(c).h("1(2)").a(b),s.h("@<1>").l(c).h("ab<1,2>"))}}
A.bH.prototype={
p(){var s,r
for(s=this.a,r=this.b;s.p();)if(r.$1(s.gn()))return!0
return!1},
gn(){return this.a.gn()},
$ia7:1}
A.O.prototype={}
A.bC.prototype={}
A.dn.prototype={
C(a){var s,r,q=this,p=new RegExp(q.a).exec(a)
if(p==null)return null
s=Object.create(null)
r=q.b
if(r!==-1)s.arguments=p[r+1]
r=q.c
if(r!==-1)s.argumentsExpr=p[r+1]
r=q.d
if(r!==-1)s.expr=p[r+1]
r=q.e
if(r!==-1)s.method=p[r+1]
r=q.f
if(r!==-1)s.receiver=p[r+1]
return s}}
A.bA.prototype={
k(a){return"Null check operator used on a null value"}}
A.cg.prototype={
k(a){var s,r=this,q="NoSuchMethodError: method not found: '",p=r.b
if(p==null)return"NoSuchMethodError: "+r.a
s=r.c
if(s==null)return q+p+"' ("+r.a+")"
return q+p+"' on '"+s+"' ("+r.a+")"}}
A.cA.prototype={
k(a){var s=this.a
return s.length===0?"Error":"Error: "+s}}
A.dh.prototype={
k(a){return"Throw of null ('"+(this.a===null?"null":"undefined")+"' from JavaScript)"}}
A.bl.prototype={}
A.bU.prototype={
k(a){var s,r=this.b
if(r!=null)return r
r=this.a
s=r!==null&&typeof r==="object"?r.stack:null
return this.b=s==null?"":s},
$iV:1}
A.al.prototype={
k(a){var s=this.constructor,r=s==null?null:s.name
return"Closure '"+A.h6(r==null?"unknown":r)+"'"},
$iaA:1,
gc7(){return this},
$C:"$1",
$R:1,
$D:null}
A.c5.prototype={$C:"$0",$R:0}
A.c6.prototype={$C:"$2",$R:2}
A.cx.prototype={}
A.cv.prototype={
k(a){var s=this.$static_name
if(s==null)return"Closure of unknown static method"
return"Closure '"+A.h6(s)+"'"}}
A.aW.prototype={
F(a,b){if(b==null)return!1
if(this===b)return!0
if(!(b instanceof A.aW))return!1
return this.$_target===b.$_target&&this.a===b.a},
gu(a){return(A.et(this.a)^A.bB(this.$_target))>>>0},
k(a){return"Closure '"+this.$_name+"' of "+("Instance of '"+A.ct(this.a)+"'")}}
A.cu.prototype={
k(a){return"RuntimeError: "+this.a}}
A.aE.prototype={
gm(a){return this.a},
gad(){return new A.bq(this,this.$ti.h("bq<1>"))},
aa(a){var s=this.b
if(s==null)return!1
return s[a]!=null},
i(a,b){var s,r,q,p,o=null
if(typeof b=="string"){s=this.b
if(s==null)return o
r=s[b]
q=r==null?o:r.b
return q}else if(typeof b=="number"&&(b&0x3fffffff)===b){p=this.c
if(p==null)return o
r=p[b]
q=r==null?o:r.b
return q}else return this.bV(b)},
bV(a){var s,r,q=this.d
if(q==null)return null
s=this.bw(q,a)
r=this.b8(s,a)
if(r<0)return null
return s[r].b},
v(a,b,c){var s,r,q,p,o,n,m=this,l=m.$ti
l.c.a(b)
l.y[1].a(c)
if(typeof b=="string"){s=m.b
m.aP(s==null?m.b=m.ap():s,b,c)}else if(typeof b=="number"&&(b&0x3fffffff)===b){r=m.c
m.aP(r==null?m.c=m.ap():r,b,c)}else{q=m.d
if(q==null)q=m.d=m.ap()
p=J.cO(b)&1073741823
o=q[p]
if(o==null)q[p]=[m.aq(b,c)]
else{n=m.b8(o,b)
if(n>=0)o[n].b=c
else o.push(m.aq(b,c))}}},
c_(a,b){var s,r,q=this,p=q.$ti
p.c.a(a)
p.h("2()").a(b)
if(q.aa(a)){s=q.i(0,a)
return s==null?p.y[1].a(s):s}r=b.$0()
q.v(0,a,r)
return r},
c0(a,b){var s=this.bA(this.b,b)
return s},
aE(a,b){var s,r,q=this
q.$ti.h("~(1,2)").a(b)
s=q.e
r=q.r
while(s!=null){b.$2(s.a,s.b)
if(r!==q.r)throw A.d(A.aX(q))
s=s.c}},
aP(a,b,c){var s,r=this.$ti
r.c.a(b)
r.y[1].a(c)
s=a[b]
if(s==null)a[b]=this.aq(b,c)
else s.b=c},
bA(a,b){var s
if(a==null)return null
s=a[b]
if(s==null)return null
this.bI(s)
delete a[b]
return s.b},
aZ(){this.r=this.r+1&1073741823},
aq(a,b){var s=this,r=s.$ti,q=new A.dc(r.c.a(a),r.y[1].a(b))
if(s.e==null)s.e=s.f=q
else{r=s.f
r.toString
q.d=r
s.f=r.c=q}++s.a
s.aZ()
return q},
bI(a){var s=this,r=a.d,q=a.c
if(r==null)s.e=q
else r.c=q
if(q==null)s.f=r
else q.d=r;--s.a
s.aZ()},
bw(a,b){return a[J.cO(b)&1073741823]},
b8(a,b){var s,r
if(a==null)return-1
s=a.length
for(r=0;r<s;++r)if(J.f_(a[r].a,b))return r
return-1},
k(a){return A.fe(this)},
ap(){var s=Object.create(null)
s["<non-identifier-key>"]=s
delete s["<non-identifier-key>"]
return s},
$ifa:1}
A.dc.prototype={}
A.bq.prototype={
gm(a){return this.a.a},
gA(a){var s=this.a
return new A.bp(s,s.r,s.e,this.$ti.h("bp<1>"))}}
A.bp.prototype={
gn(){return this.d},
p(){var s,r=this,q=r.a
if(r.b!==q.r)throw A.d(A.aX(q))
s=r.c
if(s==null){r.d=null
return!1}else{r.d=s.a
r.c=s.c
return!0}},
$ia7:1}
A.ec.prototype={
$1(a){return this.a(a)},
$S:13}
A.ed.prototype={
$2(a,b){return this.a(a,b)},
$S:14}
A.ee.prototype={
$1(a){return this.a(A.h(a))},
$S:15}
A.ap.prototype={
gq(a){return B.R},
a9(a,b,c){return c==null?new Uint8Array(a,b):new Uint8Array(a,b,c)},
b3(a){return this.a9(a,0,null)},
$iq:1,
$iap:1,
$ibi:1}
A.b1.prototype={$ib1:1}
A.bx.prototype={
gH(a){if(((a.$flags|0)&2)!==0)return new A.cJ(a.buffer)
else return a.buffer},
bx(a,b,c,d){var s=A.ad(b,0,c,d,null)
throw A.d(s)},
aU(a,b,c,d){if(b>>>0!==b||b>c)this.bx(a,b,c,d)}}
A.cJ.prototype={
a9(a,b,c){var s=A.K(this.a,b,c)
s.$flags=3
return s},
b3(a){return this.a9(0,0,null)},
$ibi:1}
A.bu.prototype={
gq(a){return B.S},
bD(a,b,c){return a.setInt8(b,c)},
$iq:1,
$ieE:1}
A.E.prototype={
gm(a){return a.length},
$iT:1}
A.bv.prototype={
i(a,b){A.r(b)
A.aO(b,a,a.length)
return a[b]},
$im:1,
$if:1,
$it:1}
A.bw.prototype={
aM(a,b,c,d){var s,r,q,p
t.x.a(d)
a.$flags&2&&A.a1(a,5)
s=a.length
this.aU(a,b,s,"start")
this.aU(a,c,s,"end")
if(b>c)A.Y(A.ad(b,0,c,null,null))
r=c-b
q=d.length
if(q<r)A.Y(A.dk("Not enough elements"))
p=q!==r?d.subarray(0,r):d
a.set(p,b)
return},
$im:1,
$if:1,
$it:1}
A.cj.prototype={
gq(a){return B.T},
$iq:1,
$icW:1}
A.ck.prototype={
gq(a){return B.U},
$iq:1,
$icX:1}
A.cl.prototype={
gq(a){return B.V},
i(a,b){A.r(b)
A.aO(b,a,a.length)
return a[b]},
$iq:1,
$id6:1}
A.cm.prototype={
gq(a){return B.W},
i(a,b){A.r(b)
A.aO(b,a,a.length)
return a[b]},
$iq:1,
$id7:1}
A.cn.prototype={
gq(a){return B.X},
i(a,b){A.r(b)
A.aO(b,a,a.length)
return a[b]},
$iq:1,
$id8:1}
A.co.prototype={
gq(a){return B.a_},
i(a,b){A.r(b)
A.aO(b,a,a.length)
return a[b]},
$iq:1,
$idq:1}
A.cp.prototype={
gq(a){return B.a0},
i(a,b){A.r(b)
A.aO(b,a,a.length)
return a[b]},
$iq:1,
$idr:1}
A.by.prototype={
gq(a){return B.a1},
gm(a){return a.length},
i(a,b){A.r(b)
A.aO(b,a,a.length)
return a[b]},
$iq:1,
$ids:1}
A.bz.prototype={
gq(a){return B.a2},
gm(a){return a.length},
i(a,b){A.r(b)
A.aO(b,a,a.length)
return a[b]},
B(a,b,c){return new Uint8Array(a.subarray(b,A.iA(b,c,a.length)))},
aN(a,b){return this.B(a,b,null)},
$iq:1,
$icy:1}
A.bQ.prototype={}
A.bR.prototype={}
A.bS.prototype={}
A.bT.prototype={}
A.a4.prototype={
h(a){return A.dV(v.typeUniverse,this,a)},
l(a){return A.ip(v.typeUniverse,this,a)}}
A.cF.prototype={}
A.dT.prototype={
k(a){return A.W(this.a,null)}}
A.cE.prototype={
k(a){return this.a}}
A.bW.prototype={$iae:1}
A.dw.prototype={
$1(a){var s=this.a,r=s.a
s.a=null
r.$0()},
$S:6}
A.dv.prototype={
$1(a){var s,r
this.a.a=t.M.a(a)
s=this.b
r=this.c
s.firstChild?s.removeChild(r):s.appendChild(r)},
$S:16}
A.dx.prototype={
$0(){this.a.$0()},
$S:7}
A.dy.prototype={
$0(){this.a.$0()},
$S:7}
A.dR.prototype={
bk(a,b){if(self.setTimeout!=null)self.setTimeout(A.c1(new A.dS(this,b),0),a)
else throw A.d(A.bG("`setTimeout()` not found."))}}
A.dS.prototype={
$0(){this.b.$0()},
$S:0}
A.cB.prototype={
aB(a){var s,r=this,q=r.$ti
q.h("1/?").a(a)
if(a==null)a=q.c.a(a)
if(!r.b)r.a.ai(a)
else{s=r.a
if(q.h("R<1>").b(a))s.aT(a)
else s.aW(a)}},
aC(a,b){var s
if(b==null)b=A.cQ(a)
s=this.a
if(this.b)s.a1(new A.Q(a,b))
else s.aj(new A.Q(a,b))}}
A.dZ.prototype={
$1(a){return this.a.$2(0,a)},
$S:3}
A.e_.prototype={
$2(a,b){this.a.$2(1,new A.bl(a,t.l.a(b)))},
$S:17}
A.e2.prototype={
$2(a,b){this.a(A.r(a),b)},
$S:18}
A.Q.prototype={
k(a){return A.c(this.a)},
$ix:1,
gO(){return this.b}}
A.b5.prototype={}
A.aq.prototype={
ar(){},
au(){},
sa2(a){this.ch=this.$ti.h("aq<1>?").a(a)},
saw(a){this.CW=this.$ti.h("aq<1>?").a(a)}}
A.aK.prototype={
gao(){return this.c<4},
bF(a,b,c,d){var s,r,q,p,o,n,m,l,k=this,j=A.L(k)
j.h("~(1)?").a(a)
t.Y.a(c)
if((k.c&4)!==0){s=$.u
j=new A.b7(s,j.h("b7<1>"))
A.h4(j.gby())
if(c!=null)j.c=s.a3(s,t.M.a(c),t.H)
return j}s=j.c
r=$.u
q=d?1:0
p=b!=null?32:0
o=t.H
s=r.a4(r,t.h.l(s).h("1(2)").a(a),o,s)
A.i6(r,b)
n=c==null?A.jh():c
r.a3(r,t.M.a(n),o)
j=j.h("aq<1>")
m=new A.aq(k,s,r,q|p,j)
m.CW=m
m.ch=m
j.a(m)
m.ay=k.c&1
l=k.e
k.e=m
m.sa2(null)
m.saw(l)
if(l==null)k.d=m
else l.sa2(m)
if(k.d==k.e)A.fT(k.a)
return m},
ag(){if((this.c&4)!==0)return new A.aI("Cannot add new events after calling close")
return new A.aI("Cannot add new events while doing an addStream")},
bu(a){var s,r,q,p,o,n=this,m=A.L(n)
m.h("~(ag<1>)").a(a)
s=n.c
if((s&2)!==0)throw A.d(A.dk(u.o))
r=n.d
if(r==null)return
q=s&1
n.c=s^3
for(m=m.h("aq<1>");r!=null;){s=r.ay
if((s&1)===q){r.ay=s|2
a.$1(r)
s=r.ay^=1
p=r.ch
if((s&4)!==0){m.a(r)
o=r.CW
if(o==null)n.d=p
else o.sa2(p)
if(p==null)n.e=o
else p.saw(o)
r.saw(r)
r.sa2(r)}r.ay&=4294967293
r=p}else r=r.ch}n.c&=4294967293
if(n.d==null)n.aS()},
aS(){if((this.c&4)!==0)if(null.gca())null.ai(null)
A.fT(this.b)},
$ifo:1,
$ifz:1,
$iar:1}
A.bV.prototype={
gao(){return A.aK.prototype.gao.call(this)&&(this.c&2)===0},
ag(){if((this.c&2)!==0)return new A.aI(u.o)
return this.bi()},
a7(a){var s,r=this
r.$ti.c.a(a)
s=r.d
if(s==null)return
if(s===r.e){r.c|=2
s.aQ(a)
r.c&=4294967293
if(r.d==null)r.aS()
return}r.bu(new A.dQ(r,a))}}
A.dQ.prototype={
$1(a){this.a.$ti.h("ag<1>").a(a).aQ(this.b)},
$S(){return this.a.$ti.h("~(ag<1>)")}}
A.cD.prototype={
aC(a,b){var s=this.a
if((s.a&30)!==0)throw A.d(A.dk("Future already completed"))
s.aj(A.iM(a,b))},
b4(a){return this.aC(a,null)}}
A.bI.prototype={
aB(a){var s,r=this.$ti
r.h("1/?").a(a)
s=this.a
if((s.a&30)!==0)throw A.d(A.dk("Future already completed"))
s.ai(r.h("1/").a(a))}}
A.aL.prototype={
bZ(a){var s
if((this.c&15)!==6)return!0
s=this.b.b
return s.a6(s,t.c1.a(this.d),a.a,t.y,t.K)},
bU(a){var s,r=this,q=r.e,p=null,o=t.z,n=t.K,m=a.a,l=r.b.b
if(t.Q.b(q))p=l.bB(l,q,m,a.b,o,n,t.l)
else p=l.a6(l,t.v.a(q),m,o,n)
try{o=r.$ti.h("2/").a(p)
return o}catch(s){if(t.b7.b(A.N(s))){if((r.c&1)!==0)throw A.d(A.a9("The error handler of Future.then must return a value of the returned future's type","onError"))
throw A.d(A.a9("The error handler of Future.catchError must return a value of the future's type","onError"))}else throw s}}}
A.B.prototype={
ae(a,b,c){var s,r,q,p=this.$ti
p.l(c).h("1/(2)").a(a)
s=$.u
if(s===B.l){if(b!=null&&!t.Q.b(b)&&!t.v.b(b))throw A.d(A.eD(b,"onError",u.c))}else{r=p.c
a=s.a4(s,c.h("@<0/>").l(r).h("1(2)").a(a),c.h("0/"),r)
if(b!=null)b=A.j2(b,s)}q=new A.B(s,c.h("B<0>"))
r=b==null?1:3
this.ah(new A.aL(q,r,a,b,p.h("@<1>").l(c).h("aL<1,2>")))
return q},
c3(a,b){return this.ae(a,null,b)},
b1(a,b,c){var s,r=this.$ti
r.l(c).h("1/(2)").a(a)
s=new A.B($.u,c.h("B<0>"))
this.ah(new A.aL(s,19,a,b,r.h("@<1>").l(c).h("aL<1,2>")))
return s},
bC(a){this.a=this.a&1|16
this.c=a},
a0(a){this.a=a.a&30|this.a&1
this.c=a.c},
ah(a){var s,r=this,q=r.a
if(q<=3){a.a=t.F.a(r.c)
r.c=a}else{if((q&4)!==0){s=t._.a(r.c)
if((s.a&24)===0){s.ah(a)
return}r.a0(s)}q=r.b
q.S(q,new A.dD(r,a))}},
b_(a){var s,r,q,p,o,n,m=this,l={}
l.a=a
if(a==null)return
s=m.a
if(s<=3){r=t.F.a(m.c)
m.c=a
if(r!=null){q=a.a
for(p=a;q!=null;p=q,q=o)o=q.a
p.a=r}}else{if((s&4)!==0){n=t._.a(m.c)
if((n.a&24)===0){n.b_(a)
return}m.a0(n)}l.a=m.a5(a)
s=m.b
s.S(s,new A.dH(l,m))}},
R(){var s=t.F.a(this.c)
this.c=null
return this.a5(s)},
a5(a){var s,r,q
for(s=a,r=null;s!=null;r=s,s=q){q=s.a
s.a=r}return r},
aW(a){var s,r=this
r.$ti.c.a(a)
s=r.R()
r.a=8
r.c=a
A.aM(r,s)},
br(a){var s=this.R()
this.a0(a)
A.aM(this,s)},
a1(a){var s=this.R()
this.bC(a)
A.aM(this,s)},
bq(a,b){A.P(a)
t.l.a(b)
this.a1(new A.Q(a,b))},
ai(a){var s=this.$ti
s.h("1/").a(a)
if(s.h("R<1>").b(a)){this.aT(a)
return}this.bn(a)},
bn(a){var s,r=this
r.$ti.c.a(a)
r.a^=2
s=r.b
s.S(s,new A.dF(r,a))},
aT(a){A.eI(this.$ti.h("R<1>").a(a),this,!1)
return},
aj(a){var s
this.a^=2
s=this.b
s.S(s,new A.dE(this,a))},
$iR:1}
A.dD.prototype={
$0(){A.aM(this.a,this.b)},
$S:0}
A.dH.prototype={
$0(){A.aM(this.b,this.a.a)},
$S:0}
A.dG.prototype={
$0(){A.eI(this.a.a,this.b,!0)},
$S:0}
A.dF.prototype={
$0(){this.a.aW(this.b)},
$S:0}
A.dE.prototype={
$0(){this.a.a1(this.b)},
$S:0}
A.dK.prototype={
$0(){var s,r,q,p,o,n,m,l,k=this,j=null
try{q=k.a.a
p=q.b.b
j=p.aA(p,t.bd.a(q.d),t.z)}catch(o){s=A.N(o)
r=A.av(o)
if(k.c&&t.n.a(k.b.a.c).a===s){q=k.a
q.c=t.n.a(k.b.a.c)}else{q=s
p=r
if(p==null)p=A.cQ(q)
n=k.a
n.c=new A.Q(q,p)
q=n}q.b=!0
return}if(j instanceof A.B&&(j.a&24)!==0){if((j.a&16)!==0){q=k.a
q.c=t.n.a(j.c)
q.b=!0}return}if(j instanceof A.B){m=k.b.a
l=new A.B(m.b,m.$ti)
j.ae(new A.dL(l,m),new A.dM(l),t.H)
q=k.a
q.c=l
q.b=!1}},
$S:0}
A.dL.prototype={
$1(a){this.a.br(this.b)},
$S:6}
A.dM.prototype={
$2(a,b){A.P(a)
t.l.a(b)
this.a.a1(new A.Q(a,b))},
$S:19}
A.dJ.prototype={
$0(){var s,r,q,p,o,n,m,l,k
try{q=this.a
p=q.a
o=p.$ti
n=o.c
m=n.a(this.b)
l=p.b.b
q.c=l.a6(l,o.h("2/(1)").a(p.d),m,o.h("2/"),n)}catch(k){s=A.N(k)
r=A.av(k)
q=s
p=r
if(p==null)p=A.cQ(q)
o=this.a
o.c=new A.Q(q,p)
o.b=!0}},
$S:0}
A.dI.prototype={
$0(){var s,r,q,p,o,n,m,l=this
try{s=t.n.a(l.a.a.c)
p=l.b
if(p.a.bZ(s)&&p.a.e!=null){p.c=p.a.bU(s)
p.b=!1}}catch(o){r=A.N(o)
q=A.av(o)
p=t.n.a(l.a.a.c)
if(p.a===r){n=l.b
n.c=p
p=n}else{p=r
n=q
if(n==null)n=A.cQ(p)
m=l.b
m.c=new A.Q(p,n)
p=m}p.b=!0}},
$S:0}
A.cC.prototype={}
A.b3.prototype={
gm(a){var s={},r=new A.B($.u,t.aQ)
s.a=0
this.b9(new A.dl(s,this),!0,new A.dm(s,r),r.gbp())
return r}}
A.dl.prototype={
$1(a){this.b.$ti.c.a(a);++this.a.a},
$S(){return this.b.$ti.h("~(1)")}}
A.dm.prototype={
$0(){var s=this.b,r=s.$ti,q=r.h("1/").a(this.a.a),p=s.R()
r.c.a(q)
s.a=8
s.c=q
A.aM(s,p)},
$S:0}
A.bJ.prototype={
gu(a){return(A.bB(this.a)^892482866)>>>0},
F(a,b){if(b==null)return!1
if(this===b)return!0
return b instanceof A.b5&&b.a===this.a}}
A.bK.prototype={
ar(){A.L(this.w).h("b4<1>").a(this)},
au(){A.L(this.w).h("b4<1>").a(this)}}
A.ag.prototype={
aQ(a){var s,r=this,q=A.L(r)
q.c.a(a)
s=r.e
if((s&8)!==0)return
if(s<64)r.a7(a)
else r.bm(new A.bL(a,q.h("bL<1>")))},
ar(){},
au(){},
bm(a){var s,r,q=this,p=q.r
if(p==null)p=q.r=new A.cG(A.L(q).h("cG<1>"))
s=p.c
if(s==null)p.b=p.c=a
else p.c=s.a=a
r=q.e
if((r&128)===0){r|=128
q.e=r
if(r<256)p.aL(q)}},
a7(a){var s,r=this,q=A.L(r).c
q.a(a)
s=r.e
r.e=s|64
r.d.c2(r.a,a,q)
r.e&=4294967231
r.bo((s&4)!==0)},
bo(a){var s,r,q=this,p=q.e
if((p&128)!==0&&q.r.c==null){p=q.e=p&4294967167
s=!1
if((p&4)!==0)if(p<256){s=q.r
s=s==null?null:s.c==null
s=s!==!1}if(s){p&=4294967291
q.e=p}}for(;;a=r){if((p&8)!==0){q.r=null
return}r=(p&4)!==0
if(a===r)break
q.e=p^64
if(r)q.ar()
else q.au()
p=q.e&=4294967231}if((p&128)!==0&&p<256)q.r.aL(q)},
$ib4:1,
$iar:1}
A.b9.prototype={
b9(a,b,c,d){var s=this.$ti
s.h("~(1)?").a(a)
t.Y.a(c)
return this.a.bF(s.h("~(1)?").a(a),d,c,b===!0)},
bY(a){return this.b9(a,null,null,null)}}
A.bM.prototype={}
A.bL.prototype={}
A.cG.prototype={
aL(a){var s,r=this
r.$ti.h("ar<1>").a(a)
s=r.a
if(s===1)return
if(s>=1){r.a=1
return}A.h4(new A.dP(r,a))
r.a=1}}
A.dP.prototype={
$0(){var s,r,q,p=this.a,o=p.a
p.a=0
if(o===3)return
s=p.$ti.h("ar<1>").a(this.b)
r=p.b
q=r.a
p.b=q
if(q==null)p.c=null
A.L(r).h("ar<1>").a(s).a7(r.b)},
$S:0}
A.b7.prototype={
bz(){var s,r=this,q=r.a-1
if(q===0){r.a=-1
s=r.c
if(s!=null){r.c=null
r.b.c1(s)}}else r.a=q},
$ib4:1}
A.cH.prototype={}
A.dt.prototype={
c1(a){var s,r,q,p,o=this
t.M.a(a)
try{q=o.aA(o,a,t.H)
return q}catch(p){s=A.N(p)
r=A.av(p)
o.P(o,s,r)}},
c2(a,b,c){var s,r,q,p,o=this
c.h("~(0)").a(a)
c.a(b)
try{q=o.a6(o,a,b,t.H,c)
return q}catch(p){s=A.N(p)
r=A.av(p)
o.P(o,s,r)}},
bJ(a,b){return new A.du(this,this.a3(this,b.h("0()").a(a),b),b)},
i(a,b){var s
while(!1){s=null.gce(null).i(0,b)
return s}return null},
P(a,b,c){var s,r,q,p,o,n,m,l
t.l.a(c)
s=null
if(s==null){A.j3(b,c)
return}r=s.gaI()
q=r.gcb()
p=$.u
try{$.u=q
s.bT(r,r.gav(),a,b,c)
$.u=p}catch(m){o=A.N(m)
n=A.av(m)
$.u=p
l=b===o?c:n
q.P(r,o,l)}},
aA(a,b,c){var s,r,q
c.h("0()").a(b)
r=$.u
if(r===a)return b.$0()
s=r
$.u=a
try{r=b.$0()
return r}finally{$.u=s}q=null.gaI()
return null.cc(q,q.gav(),a,b)},
a6(a,b,c,d,e){var s,r,q
d.h("@<0>").l(e).h("1(2)").a(b)
e.a(c)
r=$.u
if(r===a)return b.$1(c)
s=r
$.u=a
try{r=b.$1(c)
return r}finally{$.u=s}q=null.gaI()
return null.bT(q,q.gav(),a,b,c)},
bB(a,b,c,d,e,f,g){var s,r,q
e.h("@<0>").l(f).l(g).h("1(2,3)").a(b)
f.a(c)
g.a(d)
r=$.u
if(r===a)return b.$2(c,d)
s=r
$.u=a
try{r=b.$2(c,d)
return r}finally{$.u=s}q=null.gaI()
return null.cd(q,q.gav(),a,b,c,d)},
a3(a,b,c){c.h("0()").a(b)
return b},
a4(a,b,c,d){c.h("@<0>").l(d).h("1(2)").a(b)
return b},
az(a,b,c,d,e){c.h("@<0>").l(d).l(e).h("1(2,3)").a(b)
return b},
bt(a,b,c){return null},
S(a,b){A.eQ(a,t.M.a(b))
return}}
A.du.prototype={
$0(){var s=this.a
return s.aA(s,this.b,this.c)},
$S(){return this.c.h("0()")}}
A.e1.prototype={
$0(){A.hz(this.a,this.b)},
$S:0}
A.bN.prototype={
gm(a){return this.a},
gad(){return new A.bO(this,this.$ti.h("bO<1>"))},
aa(a){var s,r
if(typeof a=="string"&&a!=="__proto__"){s=this.b
return s==null?!1:s[a]!=null}else if(typeof a=="number"&&(a&1073741823)===a){r=this.c
return r==null?!1:r[a]!=null}else return this.bs(a)},
bs(a){var s=this.d
if(s==null)return!1
return this.an(this.aV(s,a),a)>=0},
i(a,b){var s,r,q
if(typeof b=="string"&&b!=="__proto__"){s=this.b
r=s==null?null:A.fv(s,b)
return r}else if(typeof b=="number"&&(b&1073741823)===b){q=this.c
r=q==null?null:A.fv(q,b)
return r}else return this.bv(b)},
bv(a){var s,r,q=this.d
if(q==null)return null
s=this.aV(q,a)
r=this.an(s,a)
return r<0?null:s[r+1]},
v(a,b,c){var s,r,q,p,o,n,m=this,l=m.$ti
l.c.a(b)
l.y[1].a(c)
if(typeof b=="string"&&b!=="__proto__"){s=m.b
m.aR(s==null?m.b=A.eJ():s,b,c)}else if(typeof b=="number"&&(b&1073741823)===b){r=m.c
m.aR(r==null?m.c=A.eJ():r,b,c)}else{q=m.d
if(q==null)q=m.d=A.eJ()
p=A.et(b)&1073741823
o=q[p]
if(o==null){A.eK(q,p,[b,c]);++m.a
m.e=null}else{n=m.an(o,b)
if(n>=0)o[n+1]=c
else{o.push(b,c);++m.a
m.e=null}}}},
aE(a,b){var s,r,q,p,o,n,m=this,l=m.$ti
l.h("~(1,2)").a(b)
s=m.aX()
for(r=s.length,q=l.c,l=l.y[1],p=0;p<r;++p){o=s[p]
q.a(o)
n=m.i(0,o)
b.$2(o,n==null?l.a(n):n)
if(s!==m.e)throw A.d(A.aX(m))}},
aX(){var s,r,q,p,o,n,m,l,k,j,i=this,h=i.e
if(h!=null)return h
h=A.fc(i.a,null,!1,t.z)
s=i.b
r=0
if(s!=null){q=Object.getOwnPropertyNames(s)
p=q.length
for(o=0;o<p;++o){h[r]=q[o];++r}}n=i.c
if(n!=null){q=Object.getOwnPropertyNames(n)
p=q.length
for(o=0;o<p;++o){h[r]=+q[o];++r}}m=i.d
if(m!=null){q=Object.getOwnPropertyNames(m)
p=q.length
for(o=0;o<p;++o){l=m[q[o]]
k=l.length
for(j=0;j<k;j+=2){h[r]=l[j];++r}}}return i.e=h},
aR(a,b,c){var s=this.$ti
s.c.a(b)
s.y[1].a(c)
if(a[b]==null){++this.a
this.e=null}A.eK(a,b,c)},
aV(a,b){return a[A.et(b)&1073741823]}}
A.b8.prototype={
an(a,b){var s,r,q
if(a==null)return-1
s=a.length
for(r=0;r<s;r+=2){q=a[r]
if(q==null?b==null:q===b)return r}return-1}}
A.bO.prototype={
gm(a){return this.a.a},
gA(a){var s=this.a
return new A.bP(s,s.aX(),this.$ti.h("bP<1>"))}}
A.bP.prototype={
gn(){var s=this.d
return s==null?this.$ti.c.a(s):s},
p(){var s=this,r=s.b,q=s.c,p=s.a
if(r!==p.e)throw A.d(A.aX(p))
else if(q>=r.length){s.d=null
return!1}else{s.d=r[q]
s.c=q+1
return!0}},
$ia7:1}
A.v.prototype={
gA(a){return new A.aF(a,a.length,A.bd(a).h("aF<v.E>"))},
V(a,b){if(!(b>=0&&b<a.length))return A.e(a,b)
return a[b]},
X(a,b,c){var s=A.bd(a)
return new A.ac(a,s.l(c).h("1(v.E)").a(b),s.h("@<v.E>").l(c).h("ac<1,2>"))},
k(a){return A.d9(a,"[","]")}}
A.aH.prototype={
aE(a,b){var s,r,q,p=A.L(this)
p.h("~(1,2)").a(b)
for(s=this.gad(),s=s.gA(s),p=p.y[1];s.p();){r=s.gn()
q=this.i(0,r)
b.$2(r,q==null?p.a(q):q)}},
gm(a){var s=this.gad()
return s.gm(s)},
k(a){return A.fe(this)},
$ibs:1}
A.df.prototype={
$2(a,b){var s,r=this.a
if(!r.a)this.b.a+=", "
r.a=!1
r=this.b
s=A.c(a)
r.a=(r.a+=s)+": "
s=A.c(b)
r.a+=s},
$S:20}
A.c4.prototype={}
A.cS.prototype={
I(a){var s
t.L.a(a)
s=a.length
if(s===0)return""
s=new A.dA("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/").bO(a,0,s,!0)
s.toString
return A.hW(s)}}
A.dA.prototype={
bO(a,b,c,d){var s,r,q,p,o
t.L.a(a)
s=this.a
r=(s&3)+(c-b)
q=B.h.bG(r,3)
p=q*4
if(r-q*3>0)p+=4
o=new Uint8Array(p)
this.a=A.i5(this.b,a,b,c,!0,o,0,s)
if(p>0)return o
return null}}
A.cR.prototype={
I(a){var s,r,q,p=A.fl(0,null,a.length)
if(0===p)return new Uint8Array(0)
s=new A.dz()
r=s.bK(a,0,p)
r.toString
q=s.a
if(q<-1)A.Y(A.aY("Missing padding character",a,p))
if(q>0)A.Y(A.aY("Invalid length, must be multiple of four",a,p))
s.a=-1
return r}}
A.dz.prototype={
bK(a,b,c){var s,r=this,q=r.a
if(q<0){r.a=A.ft(a,b,c,q)
return null}if(b===c)return new Uint8Array(0)
s=A.i2(a,b,c,q)
r.a=A.i4(a,b,c,s,0,r.a)
return s}}
A.ay.prototype={}
A.c8.prototype={}
A.c9.prototype={
F(a,b){if(b==null)return!1
return b instanceof A.c9&&this.a===b.a&&this.b===b.b&&this.c===b.c},
gu(a){return A.hJ(this.a,this.b)},
k(a){var s=this,r=A.hx(A.hR(s)),q=A.ca(A.hP(s)),p=A.ca(A.hL(s)),o=A.ca(A.hM(s)),n=A.ca(A.hO(s)),m=A.ca(A.hQ(s)),l=A.f8(A.hN(s)),k=s.b,j=k===0?"":A.f8(k)
k=r+"-"+q
if(s.c)return k+"-"+p+" "+o+":"+n+":"+m+"."+l+j+"Z"
else return k+"-"+p+" "+o+":"+n+":"+m+"."+l+j}}
A.dB.prototype={
k(a){return this.ak()}}
A.x.prototype={
gO(){return A.hK(this)}}
A.c2.prototype={
k(a){var s=this.a
if(s!=null)return"Assertion failed: "+A.cV(s)
return"Assertion failed"}}
A.ae.prototype={}
A.a3.prototype={
gam(){return"Invalid argument"+(!this.a?"(s)":"")},
gal(){return""},
k(a){var s=this,r=s.c,q=r==null?"":" ("+r+")",p=s.d,o=p==null?"":": "+A.c(p),n=s.gam()+q+o
if(!s.a)return n
return n+s.gal()+": "+A.cV(s.gaF())},
gaF(){return this.b}}
A.b2.prototype={
gaF(){return A.fI(this.b)},
gam(){return"RangeError"},
gal(){var s,r=this.e,q=this.f
if(r==null)s=q!=null?": Not less than or equal to "+A.c(q):""
else if(q==null)s=": Not greater than or equal to "+A.c(r)
else if(q>r)s=": Not in inclusive range "+A.c(r)+".."+A.c(q)
else s=q<r?": Valid value range is empty":": Only valid value is "+A.c(r)
return s}}
A.cb.prototype={
gaF(){return A.r(this.b)},
gam(){return"RangeError"},
gal(){if(A.r(this.b)<0)return": index must not be negative"
var s=this.f
if(s===0)return": no indices are valid"
return": index should be less than "+s},
gm(a){return this.f}}
A.bF.prototype={
k(a){return"Unsupported operation: "+this.a}}
A.cz.prototype={
k(a){return"UnimplementedError: "+this.a}}
A.aI.prototype={
k(a){return"Bad state: "+this.a}}
A.c7.prototype={
k(a){var s=this.a
if(s==null)return"Concurrent modification during iteration."
return"Concurrent modification during iteration: "+A.cV(s)+"."}}
A.cq.prototype={
k(a){return"Out of Memory"},
gO(){return null},
$ix:1}
A.bD.prototype={
k(a){return"Stack Overflow"},
gO(){return null},
$ix:1}
A.dC.prototype={
k(a){return"Exception: "+this.a}}
A.cY.prototype={
k(a){var s,r,q,p,o,n,m,l,k,j,i=this.a,h=""!==i?"FormatException: "+i:"FormatException",g=this.c,f=this.b,e=g<0||g>f.length
if(e)g=null
if(g==null){if(f.length>78)f=B.j.a_(f,0,75)+"..."
return h+"\n"+f}for(s=f.length,r=1,q=0,p=!1,o=0;o<g;++o){if(!(o<s))return A.e(f,o)
n=f.charCodeAt(o)
if(n===10){if(q!==o||!p)++r
q=o+1
p=!1}else if(n===13){++r
q=o+1
p=!0}}h=r>1?h+(" (at line "+r+", character "+(g-q+1)+")\n"):h+(" (at character "+(g+1)+")\n")
for(o=g;o<s;++o){if(!(o>=0))return A.e(f,o)
n=f.charCodeAt(o)
if(n===10||n===13){s=o
break}}m=""
if(s-q>78){l="..."
if(g-q<75){k=q+75
j=q}else{if(s-g<75){j=s-75
k=s
l=""}else{j=g-36
k=g+36}m="..."}}else{k=s
j=q
l=""}return h+m+B.j.a_(f,j,k)+l+"\n"+B.j.aK(" ",g-j+m.length)+"^\n"}}
A.f.prototype={
X(a,b,c){var s=A.L(this)
return A.hH(this,s.l(c).h("1(f.E)").a(b),s.h("f.E"),c)},
gm(a){var s,r=this.gA(this)
for(s=0;r.p();)++s
return s},
V(a,b){var s,r
A.fk(b,"index")
s=this.gA(this)
for(r=b;s.p();){if(r===0)return s.gn();--r}throw A.d(A.f9(b,b-r,this,"index"))},
k(a){return A.hB(this,"(",")")}}
A.z.prototype={
gu(a){return A.j.prototype.gu.call(this,0)},
k(a){return"null"}}
A.j.prototype={$ij:1,
F(a,b){return this===b},
gu(a){return A.bB(this)},
k(a){return"Instance of '"+A.ct(this)+"'"},
gq(a){return A.jp(this)},
toString(){return this.k(this)}}
A.cI.prototype={
k(a){return""},
$iV:1}
A.cw.prototype={
gm(a){return this.a.length},
k(a){var s=this.a
return s.charCodeAt(0)==0?s:s}}
A.dg.prototype={
k(a){return"Promise was rejected with a value of `"+(this.a?"undefined":"null")+"`."}}
A.d5.prototype={
$2(a,b){var s=t.g
this.a.ae(new A.d3(s.a(a)),new A.d4(s.a(b)),t.X)},
$S:21}
A.d3.prototype={
$1(a){var s=this.a
s.call(s,a)
return a},
$S:4}
A.d4.prototype={
$2(a,b){var s=A.iB(A.P(a),t.l.a(b)),r=this.a
r.call(r,s)
return s},
$S:22}
A.eg.prototype={
$1(a){var s,r,q,p
if(A.fR(a))return a
s=this.a
if(s.aa(a))return s.i(0,a)
if(t.f.b(a)){r={}
s.v(0,a,r)
for(s=a.gad(),s=s.gA(s);s.p();){q=s.gn()
r[q]=this.$1(a.i(0,q))}return r}else if(t.R.b(a)){p=[]
s.v(0,a,p)
B.d.b2(p,J.ho(a,this,t.z))
return p}else return a},
$S:4}
A.eu.prototype={
$1(a){return this.a.aB(this.b.h("0/?").a(a))},
$S:3}
A.ev.prototype={
$1(a){if(a==null)return this.a.b4(new A.dg(a===undefined))
return this.a.b4(a)},
$S:3}
A.e3.prototype={
$1(a){var s,r,q,p,o,n,m,l,k,j,i,h,g
if(A.fQ(a))return a
s=this.a
a.toString
if(s.aa(a))return s.i(0,a)
if(a instanceof Date){r=a.getTime()
if(r<-864e13||r>864e13)A.Y(A.ad(r,-864e13,864e13,"millisecondsSinceEpoch",null))
return new A.c9(r,0,!0)}if(a instanceof RegExp)throw A.d(A.a9("structured clone of RegExp",null))
if(a instanceof Promise)return A.aj(a,t.X)
q=Object.getPrototypeOf(a)
if(q===Object.prototype||q===null){p=t.X
o=A.br(p,p)
s.v(0,a,o)
n=Object.keys(a)
m=[]
for(s=n.length,l=0;l<n.length;n.length===s||(0,A.bf)(n),++l)m.push(A.fY(n[l]))
for(k=0;k<n.length;++k){j=n[k]
if(!(k<m.length))return A.e(m,k)
i=m[k]
if(j!=null)o.v(0,i,this.$1(a[j]))}return o}if(a instanceof Array){h=a
o=[]
s.v(0,a,o)
g=A.r(a.length)
for(k=0;k<g;++k){if(!(k<h.length))return A.e(h,k)
o.push(this.$1(h[k]))}return o}return a},
$S:4}
A.dN.prototype={
bj(){var s=self.crypto
if(s!=null)if(s.getRandomValues!=null)return
throw A.d(A.bG("No source of cryptographically secure random numbers available."))},
aG(a){var s,r,q,p,o,n,m,l,k=null
if(a<=0||a>4294967296)throw A.d(new A.b2(k,k,!1,k,k,"max must be in range 0 < max \u2264 2^32, was "+a))
if(a>255)if(a>65535)s=a>16777215?4:3
else s=2
else s=1
r=this.a
r.$flags&2&&A.a1(r,11)
r.setUint32(0,0,!1)
q=4-s
p=A.r(Math.pow(256,s))
for(o=a-1,n=(a&o)>>>0===0;;){crypto.getRandomValues(J.f2(B.t.gH(r),q,s))
m=r.getUint32(0,!1)
if(n)return(m&o)>>>0
l=m%a
if(m-l+a<p)return l}}}
A.bk.prototype={}
A.az.prototype={
ac(a,b){return this.bR(a,b)},
bR(a1,a2){var s=0,r=A.I(t.a5),q,p=2,o=[],n=this,m,l,k,j,i,h,g,f,e,d,c,b,a,a0
var $async$ac=A.J(function(a3,a4){if(a3===1){o.push(a4)
s=p}for(;;)switch(s){case 0:c=$.w()
b=""+a2.length
c.j(B.k,"encodeFunction: buffer "+b,null,null)
h=n.d.K(0)
m=h==null?null:h.b
l=0
if(m==null){c.j(B.c,"encodeFunction: no secretKey for index "+A.c(l)+", cannot encrypt",null,null)
q=null
s=1
break}h=Date.now()
g=new DataView(new ArrayBuffer(12))
f=n.a
if(f===-1)f=n.a=$.ez().aG(65535)
g.setUint32(0,$.ez().aG(Math.max(0,4294967295))>>>0,!1)
g.setUint32(4,h,!1)
g.setUint32(8,h-B.h.af(f,65535),!1)
n.a=f+1
k=J.eA(B.t.gH(g))
e=new DataView(new ArrayBuffer(2))
e.setInt8(0,12)
e.setInt8(1,A.r(l))
p=4
h=A.b(A.b(n.f.crypto).subtle)
f=A.i(A.k(["name","AES-GCM","iv",k],t.N,t.K))
if(f==null)f=A.P(f)
a0=t.a
s=7
return A.n(A.aj(A.b(h.encrypt(f,m,a2)),t.X),$async$ac)
case 7:j=a0.a(a4)
c.j(B.b,"encodeFunction: encrypted buffer: "+b+", cipherText: "+A.K(j,0,null).length,null,null)
b=A.K(j,0,null)
q=new A.bk(b,l,k)
s=1
break
p=2
s=6
break
case 4:p=3
a=o.pop()
i=A.N(a)
$.w().j(B.c,"encodeFunction encrypt: e "+J.Z(i),null,null)
throw a
s=6
break
case 3:s=2
break
case 6:case 1:return A.G(q,r)
case 2:return A.F(o.at(-1),r)}})
return A.H($async$ac,r)},
U(a,b){return this.bN(a,b)},
bN(a4,a5){var s=0,r=A.I(t.E),q,p=2,o=[],n=this,m,l,k,j,i,h,g,f,e,d,c,b,a,a0,a1,a2,a3
var $async$U=A.J(function(a6,a7){if(a6===1){o.push(a7)
s=p}for(;;)switch(s){case 0:a1={}
a1.a=0
e=$.w()
d=a5.a
e.j(B.k,"decodeFunction: data packet lenght "+d.length,null,null)
a1.b=a1.c=null
m=0
p=4
c={}
b=a5.c
l=b.length
k=a5.b
j=b
i=d
a=a1.b=n.d.K(m)
e.j(B.b,"decodeFunction: start decrypting data packet length "+J.aV(i)+", ivLength "+A.c(l)+", keyIndex "+A.c(k)+", iv "+A.c(j),null,null)
if(a==null||!n.d.c){q=null
s=1
break}c.a=a
h=new A.cT(a1,c,n,j,i,m)
g=new A.cU(a1,c,n,h)
p=8
s=11
return A.n(h.$0(),$async$U)
case 11:p=4
s=10
break
case 8:p=7
a2=o.pop()
f=A.N(a2)
e=$.w()
e.j(B.b,"decodeFunction: kInternalError catch "+A.c(f),null,null)
s=12
return A.n(g.$0(),$async$U)
case 12:s=10
break
case 7:s=4
break
case 10:d=a1.c
if(d==null){a1=A.a6(u.r)
throw A.d(a1)}c=n.d
c.r=0
c.c=!0
e.j(B.b,u.f+J.aV(i)+", decrypted: "+A.K(d,0,null).length,null,null)
a1=a1.c
a1.toString
a1=A.K(a1,0,null)
q=a1
s=1
break
p=2
s=6
break
case 4:p=3
a3=o.pop()
n.d.b5()
throw a3
s=6
break
case 3:s=2
break
case 6:case 1:return A.G(q,r)
case 2:return A.F(o.at(-1),r)}})
return A.H($async$U,r)}}
A.cT.prototype={
$0(){var s=0,r=A.I(t.H),q=this,p,o,n,m,l,k,j
var $async$$0=A.J(function(a,b){if(a===1)return A.F(b,r)
for(;;)switch(s){case 0:m=q.c
l=A.b(A.b(m.f.crypto).subtle)
k=A.i(A.k(["name","AES-GCM","iv",q.d],t.N,t.K))
if(k==null)k=A.P(k)
p=q.b
j=t.a
s=2
return A.n(A.aj(A.b(l.decrypt(k,p.a.b,q.e)),t.X),$async$$0)
case 2:o=j.a(b)
k=q.a
k.c=o
l=$.w()
l.j(B.b,u.D+A.K(o,0,null).length,null,null)
n=k.c
if(n==null)throw A.d(A.a6("[decryptFrameInternal] could not decrypt"))
l.j(B.b,u.D+A.K(n,0,null).length,null,null)
s=p.a!==k.b?3:4
break
case 3:l.j(B.k,u.E,null,null)
s=5
return A.n(m.d.L(p.a,q.f),$async$$0)
case 5:case 4:return A.G(null,r)}})
return A.H($async$$0,r)},
$S:2}
A.cU.prototype={
$0(){var s=0,r=A.I(t.H),q=this,p,o,n,m,l,k,j,i,h
var $async$$0=A.J(function(a,b){if(a===1)return A.F(b,r)
for(;;)switch(s){case 0:n=q.a
m=n.a
l=q.c
k=l.d
j=k.d
i=j.c
if(m>=i||i<=0)throw A.d(A.a6(u.u))
m=q.b
s=2
return A.n(k.M(m.a.a,j.b),$async$$0)
case 2:p=b
s=3
return A.n(l.d.N(m.a.a,J.eB(p)),$async$$0)
case 3:o=b
l=l.d
h=m
s=4
return A.n(l.J(o,l.d.b),$async$$0)
case 4:h.a=b;++n.a
s=5
return A.n(q.d.$0(),$async$$0)
case 5:return A.G(null,r)}})
return A.H($async$$0,r)},
$S:2}
A.a5.prototype={
ak(){return"CryptorError."+this.b}}
A.d2.prototype={}
A.am.prototype={
gb6(){if(this.b==null)return!1
return this.r},
Z(a,b,c,d,e,f){return this.bf(a,b,c,d,e,f)},
be(a,b,c,d,e){return this.Z(null,a,b,c,d,e)},
bf(a,b,c,d,e,f){var s=0,r=A.I(t.H),q=this,p,o,n,m
var $async$Z=A.J(function(g,h){if(g===1)return A.F(h,r)
for(;;)switch(s){case 0:m=$.w()
m.j(B.f,"setupTransform "+c+" kind "+b,null,null)
q.f=b
if(a!=null){m.j(B.f,"setting codec on cryptor to "+a,null,null)
q.d=a}m=t.N
p=A.b(new v.G.TransformStream(A.b(A.i(A.k(["transform",A.fL(new A.d1(q,c))],m,t.g)))))
try{A.b(A.b(d.pipeThrough(p)).pipeTo(f))}catch(l){o=A.N(l)
$.w().j(B.c,"e "+J.Z(o),null,null)
if(q.w!==B.r){q.w=B.r
q.y.postMessage(A.i(A.k(["type","cryptorState","msgType","event","participantId",q.b,"state","internalError","error","Internal error: "+J.Z(o)],m,t.T)))}}q.c=e
return A.G(null,r)}})
return A.H($async$Z,r)},
aJ(a,b){var s,r,q,p,o,n=null,m=t.a.a(a.data),l="",k=A.K(m,0,n)
if("type" in a){l=A.h(a.type)
$.w().j(B.b,"frameType: "+l,n,n)}if(b!=null&&b.toLowerCase()==="h264"){t.p.a(k)
s=A.jo(k)
for(m=s.length,r=k.length,q=0;q<s.length;s.length===m||(0,A.bf)(s),++q){p=s[q]
if(!(p<r))return A.e(k,p)
o=k[p]&31
switch(o){case 5:case 1:m=p+2
$.w().j(B.b,"unEncryptedBytes NALU of type "+o+", offset "+m,n,n)
return m
default:$.w().j(B.b,"skipping NALU of type "+o,n,n)
break}}throw A.d(A.a6("Could not find NALU"))}switch(l){case"key":return 10
case"delta":return 3
case"audio":return 1
default:return 0}},
ba(a){var s,r,q,p,o
new Uint8Array(0)
s=t.a.a(a.data)
r=A.K(s,0,null)
if("type" in a){q=A.h(a.type)
$.w().j(B.b,"frameType: "+q,null,null)}else q=""
p=A.r(A.b(a.getMetadata()).synchronizationSource)
if("rtpTimestamp" in A.b(a.getMetadata()))o=B.h.c4(A.r(A.b(a.getMetadata()).rtpTimestamp))
else o="timestamp" in a?A.r(A.fH(a.timestamp)):0
return new A.d2(q,p,o,r)},
aD(a,b,c){a.data=t.a.a(B.e.gH(c.aH()))
b.enqueue(a)},
ab(a,b){return this.bQ(a,b)},
bQ(a6,a7){var s=0,r=A.I(t.H),q,p=2,o=[],n=this,m,l,k,j,i,h,g,f,e,d,c,b,a,a0,a1,a2,a3,a4,a5
var $async$ab=A.J(function(a8,a9){if(a8===1){o.push(a9)
s=p}for(;;)switch(s){case 0:p=4
d=!0
if(n.gb6()){c=t.a
b=c.a(a6.data)
if(!(b.byteLength===0)){d=c.a(a6.data)
d=d.byteLength===0}}if(d){if(n.e.d.r){s=1
break}a7.enqueue(a6)
s=1
break}m=n.ba(a6)
d=$.w()
d.j(B.k,"encodeFunction: buffer "+m.d.length+", synchronizationSource "+m.b+" frameType "+m.a,null,null)
c=n.e.K(n.x)
l=c==null?null:c.b
k=n.x
if(l==null){if(n.w!==B.p){n.w=B.p
d=n.b
c=n.c
b=n.f
b===$&&A.ax()
n.y.postMessage(A.i(A.k(["type","cryptorState","msgType","event","participantId",d,"trackId",c,"kind",b,"state","missingKey","error","Missing key for track "+c],t.N,t.T)))}s=1
break}c=n.f
c===$&&A.ax()
j=c==="video"?n.aJ(a6,n.d):1
b=m.b
a=m.c
a0=new DataView(new ArrayBuffer(12))
c=n.a
if(c.i(0,b)==null)c.v(0,b,$.ez().aG(65535))
a1=c.i(0,b)
if(a1==null)a1=0
a0.setUint32(0,b,!1)
a0.setUint32(4,a,!1)
a0.setUint32(8,a-B.h.af(a1,65535),!1)
c.v(0,b,a1+1)
i=J.eA(B.t.gH(a0))
h=new DataView(new ArrayBuffer(2))
c=h
c.$flags&2&&A.a1(c,6)
J.f1(c,0,12)
c=h
b=A.r(k)
c.$flags&2&&A.a1(c,6)
J.f1(c,1,b)
b=n.y
c=A.b(A.b(b.crypto).subtle)
a=t.N
a2=A.i(A.k(["name","AES-GCM","iv",i,"additionalData",B.e.B(m.d,0,j)],a,t.K))
if(a2==null)a2=A.P(a2)
a5=t.a
s=7
return A.n(A.aj(A.b(c.encrypt(a2,l,B.e.B(m.d,j,m.d.length))),t.X),$async$ab)
case 7:g=a5.a(a9)
d.j(B.b,"encodeFunction: encrypted buffer: "+m.d.length+", cipherText: "+A.K(g,0,null).length,null,null)
c=$.cN()
f=new A.b6(c)
J.bg(f,new Uint8Array(A.at(B.e.B(m.d,0,j))))
J.bg(f,A.K(g,0,null))
J.bg(f,i)
J.bg(f,J.eA(J.eB(h)))
n.aD(a6,a7,f)
if(n.w!==B.i){n.w=B.i
b.postMessage(A.i(A.k(["type","cryptorState","msgType","event","participantId",n.b,"trackId",n.c,"kind",n.f,"state","ok","error","encryption ok"],a,t.T)))}d.j(B.b,"encodeFunction[CryptorError.kOk]: frame enqueued kind "+n.f+",codec "+A.c(n.d)+" headerLength: "+A.c(j)+",  timestamp: "+m.c+", ssrc: "+m.b+", data length: "+m.d.length+", encrypted length: "+f.aH().length+", iv "+A.c(i),null,null)
p=2
s=6
break
case 4:p=3
a4=o.pop()
e=A.N(a4)
$.w().j(B.c,"encodeFunction encrypt: e "+J.Z(e),null,null)
if(n.w!==B.z){n.w=B.z
d=n.b
c=n.c
b=n.f
b===$&&A.ax()
n.y.postMessage(A.i(A.k(["type","cryptorState","msgType","event","participantId",d,"trackId",c,"kind",b,"state","encryptError","error",J.Z(e)],t.N,t.T)))}s=6
break
case 3:s=2
break
case 6:case 1:return A.G(q,r)
case 2:return A.F(o.at(-1),r)}})
return A.H($async$ab,r)},
T(a,b){return this.bM(a,b)},
bM(b0,b1){var s=0,r=A.I(t.H),q,p=2,o=[],n=this,m,l,k,j,i,h,g,f,e,d,c,b,a,a0,a1,a2,a3,a4,a5,a6,a7,a8,a9
var $async$T=A.J(function(b2,b3){if(b2===1){o.push(b3)
s=p}for(;;)switch(s){case 0:a6={}
a7=n.ba(b0)
a6.a=0
c=$.w()
c.j(B.k,"decodeFunction: frame lenght "+a7.d.length,null,null)
a6.b=a6.c=null
a6.d=n.x
if(!n.gb6()||a7.d.length===0){n.z.bb()
if(n.e.d.r){s=1
break}c.j(B.k,"enqueing empty frame",null,null)
b1.enqueue(b0)
c.j(B.b,"enqueing silent frame",null,null)
s=1
break}b=n.e.d.e
if(b!=null){a=a7.d
a0=b.length
a1=a0+1
if(a.length>a1){a2=B.e.B(a7.d,a7.d.length-a0-1,a7.d.length-1)
c.j(B.b,"magicBytesBuffer "+A.c(a2)+", magicBytes "+A.c(b),null,null)
a=n.z
if(A.d9(a2,"[","]")===A.d9(b,"[","]")){++a.a
if(a.b==null)a.b=Date.now()
a.c=Date.now()
if(a.a<100)if(a.b!=null){a6=Date.now()
a=a.b
a.toString
a=a6-a<2000
a6=a}else a6=!0
else a6=!1
if(a6){a6=B.e.aN(a7.d,a7.d.length-1)
if(0>=a6.length){q=A.e(a6,0)
s=1
break}c.j(B.b,"ecodeFunction: skip uncrypted frame, type "+a6[0],null,null)
e=new A.b6($.cN())
e.t(0,new Uint8Array(A.at(B.e.B(a7.d,0,a7.d.length-a1))))
n.aD(b0,b1,e)
c.j(B.k,"ecodeFunction: enqueing silent frame",null,null)
b1.enqueue(b0)}else c.j(B.b,"ecodeFunction: SIF limit reached, dropping frame",null,null)
c.j(B.b,"ecodeFunction: enqueing silent frame",null,null)
b1.enqueue(b0)
s=1
break}else a.bb()}}p=4
b={}
a=n.f
a===$&&A.ax()
m=a==="video"?n.aJ(b0,n.d):1
l=B.e.aN(a7.d,a7.d.length-2)
k=J.f0(l,0)
j=J.f0(l,1)
a0=a7.d
a1=a7.d
a3=k
if(typeof a3!=="number"){q=A.jr(a3)
s=1
break}i=B.e.B(a0,a1.length-a3-2,a7.d.length-2)
a4=a6.b=n.e.K(j)
a6.d=j
c.j(B.b,"decodeFunction: start decrypting frame headerLength "+A.c(m)+" "+a7.d.length+" frameTrailer "+A.c(l)+", ivLength "+A.c(k)+", keyIndex "+A.c(j)+", iv "+A.c(i),null,null)
if(a4==null||!n.e.c){if(n.w!==B.p){n.w=B.p
a6=n.b
c=n.c
n.y.postMessage(A.i(A.k(["type","cryptorState","msgType","event","participantId",a6,"trackId",c,"kind",n.f,"state","missingKey","error","Missing key for track "+c],t.N,t.T)))}s=1
break}b.a=a4
h=new A.cZ(a6,b,n,i,a7,m,k)
g=new A.d_(a6,b,n,h)
p=8
s=11
return A.n(h.$0(),$async$T)
case 11:p=4
s=10
break
case 8:p=7
a8=o.pop()
f=A.N(a8)
n.w=B.r
c=$.w()
c.j(B.b,"decodeFunction: kInternalError catch "+A.c(f),null,null)
s=12
return A.n(g.$0(),$async$T)
case 12:s=10
break
case 7:s=4
break
case 10:b=a6.c
if(b==null){a6=A.a6(u.r)
throw A.d(a6)}a=n.e
a.r=0
a.c=!0
c.j(B.b,u.f+a7.d.length+", decrypted: "+A.K(b,0,null).length,null,null)
b=$.cN()
e=new A.b6(b)
J.bg(e,new Uint8Array(A.at(B.e.B(a7.d,0,m))))
a6=a6.c
a6.toString
J.bg(e,A.K(a6,0,null))
n.aD(b0,b1,e)
if(n.w!==B.i){n.w=B.i
n.y.postMessage(A.i(A.k(["type","cryptorState","msgType","event","participantId",n.b,"trackId",n.c,"kind",n.f,"state","ok","error","decryption ok"],t.N,t.T)))}c.j(B.k,"decodeFunction[CryptorError.kOk]: decryption success kind "+n.f+", headerLength: "+A.c(m)+", timestamp: "+a7.c+", ssrc: "+a7.b+", data length: "+a7.d.length+", decrypted length: "+e.aH().length+", keyindex "+A.c(j)+" iv "+A.c(i),null,null)
p=2
s=6
break
case 4:p=3
a9=o.pop()
d=A.N(a9)
if(n.w!==B.y){n.w=B.y
a6=n.b
c=n.c
b=n.f
b===$&&A.ax()
n.y.postMessage(A.i(A.k(["type","cryptorState","msgType","event","participantId",a6,"trackId",c,"kind",b,"state","decryptError","error",J.Z(d)],t.N,t.T)))}n.e.b5()
s=6
break
case 3:s=2
break
case 6:case 1:return A.G(q,r)
case 2:return A.F(o.at(-1),r)}})
return A.H($async$T,r)}}
A.d1.prototype={
$2(a,b){var s,r
A.b(a)
A.b(b)
s=this.a
r=t.P
return A.hA((this.b==="encode"?s.gbP():s.gbL()).$2(a,b).c3(new A.d0(),r),r)},
$S:23}
A.d0.prototype={
$1(a){return null},
$S:24}
A.cZ.prototype={
$0(){var s=0,r=A.I(t.H),q=this,p,o,n,m,l,k,j,i,h,g,f
var $async$$0=A.J(function(a,b){if(a===1)return A.F(b,r)
for(;;)switch(s){case 0:n=q.c
m=n.y
l=A.b(A.b(m.crypto).subtle)
k=q.e
j=k.d
i=q.f
h=t.N
g=A.i(A.k(["name","AES-GCM","iv",q.d,"additionalData",B.e.B(j,0,i)],h,t.K))
if(g==null)g=A.P(g)
p=q.b
f=t.a
s=2
return A.n(A.aj(A.b(l.decrypt(g,p.a.b,B.e.B(j,i,j.length-q.r-2))),t.X),$async$$0)
case 2:o=f.a(b)
j=q.a
j.c=o
i=$.w()
i.j(B.b,u.D+A.K(o,0,null).length,null,null)
l=j.c
if(l==null)throw A.d(A.a6("[decryptFrameInternal] could not decrypt"))
i.j(B.b,u.D+A.K(l,0,null).length,null,null)
s=p.a!==j.b?3:4
break
case 3:i.j(B.k,u.E,null,null)
s=5
return A.n(n.e.L(p.a,j.d),$async$$0)
case 5:case 4:l=n.w
if(l!==B.i&&l!==B.A&&j.a>0){i.j(B.b,"decodeFunction::decryptFrameInternal: KeyRatcheted: ssrc "+k.b+" timestamp "+k.c+" ratchetCount "+j.a+"  participantId: "+A.c(n.b),null,null)
i.j(B.b,"decodeFunction::decryptFrameInternal: ratchetKey: lastError != CryptorError.kKeyRatcheted, reset state to kKeyRatcheted",null,null)
n.w=B.A
l=n.b
k=n.c
n=n.f
n===$&&A.ax()
m.postMessage(A.i(A.k(["type","cryptorState","msgType","event","participantId",l,"trackId",k,"kind",n,"state","keyRatcheted","error","Key ratcheted ok"],h,t.T)))}return A.G(null,r)}})
return A.H($async$$0,r)},
$S:2}
A.d_.prototype={
$0(){var s=0,r=A.I(t.H),q=this,p,o,n,m,l,k,j,i,h
var $async$$0=A.J(function(a,b){if(a===1)return A.F(b,r)
for(;;)switch(s){case 0:n=q.a
m=n.a
l=q.c
k=l.e
j=k.d
i=j.c
if(m>=i||i<=0)throw A.d(A.a6(u.u))
m=q.b
s=2
return A.n(k.M(m.a.a,j.b),$async$$0)
case 2:p=b
s=3
return A.n(l.e.N(m.a.a,J.eB(p)),$async$$0)
case 3:o=b
l=l.e
h=m
s=4
return A.n(l.J(o,l.d.b),$async$$0)
case 4:h.a=b;++n.a
s=5
return A.n(q.d.$0(),$async$$0)
case 5:return A.G(null,r)}})
return A.H($async$$0,r)},
$S:2}
A.ch.prototype={
ak(){return"KeyDerivationAlgorithm."+this.b}}
A.db.prototype={
k(a){var s=this
return"KeyOptions{sharedKey: "+s.a+", ratchetWindowSize: "+s.c+", failureTolerance: "+s.d+", uncryptedMagicBytes: "+A.c(s.e)+", ratchetSalt: "+A.c(s.b)+"}"}}
A.ci.prototype={
G(a){var s,r,q=this,p=q.c
if(p.a)return q.Y()
s=q.d
r=s.i(0,a)
if(r==null){r=A.fg(p,a,q.a)
p=q.f
if(p.length!==0)r.bd(p)
s.v(0,a,r)}return r},
Y(){var s=this,r=s.e
return r==null?s.e=A.fg(s.c,"shared-key",s.a):r}}
A.b_.prototype={}
A.cr.prototype={
b5(){var s=this,r=s.d.d
if(r<0)return
if(++s.r>r){$.w().j(B.c,"key for "+s.f+" is being marked as invalid",null,null)
s.c=!1}},
W(a){var s=0,r=A.I(t.E),q,p=2,o=[],n=this,m,l,k,j,i,h,g
var $async$W=A.J(function(b,c){if(b===1){o.push(c)
s=p}for(;;)switch(s){case 0:j=n.K(a)
i=j==null?null:j.a
if(i==null){q=null
s=1
break}p=4
g=t.a
s=7
return A.n(A.aj(A.b(A.b(A.b(n.e.crypto).subtle).exportKey("raw",i)),t.X),$async$W)
case 7:m=g.a(c)
j=A.K(m,0,null)
q=j
s=1
break
p=2
s=6
break
case 4:p=3
h=o.pop()
l=A.N(h)
$.w().j(B.c,"exportKey: "+A.c(l),null,null)
q=null
s=1
break
s=6
break
case 3:s=2
break
case 6:case 1:return A.G(q,r)
case 2:return A.F(o.at(-1),r)}})
return A.H($async$W,r)},
E(a){var s=0,r=A.I(t.E),q,p=this,o,n,m,l
var $async$E=A.J(function(b,c){if(b===1)return A.F(c,r)
for(;;)switch(s){case 0:m=p.K(a)
l=m==null?null:m.a
if(l==null){q=null
s=1
break}m=p.d.b
s=3
return A.n(p.M(l,m),$async$E)
case 3:o=c
s=5
return A.n(p.N(l,B.e.gH(o)),$async$E)
case 5:s=4
return A.n(p.J(c,m),$async$E)
case 4:n=c
s=6
return A.n(p.L(n,a==null?p.a:a),$async$E)
case 6:q=o
s=1
break
case 1:return A.G(q,r)}})
return A.H($async$E,r)},
N(a,b){var s=0,r=A.I(t.m),q,p=this,o
var $async$N=A.J(function(c,d){if(c===1)return A.F(d,r)
for(;;)switch(s){case 0:o=t.m
s=3
return A.n(A.aj(A.eR(A.b(A.b(p.e.crypto).subtle),"importKey",["raw",t.a.a(b),A.P(A.b(a.algorithm).name),!1,t.c.a(A.i(A.M(["deriveBits","deriveKey"],t.s)))],o),o),$async$N)
case 3:q=d
s=1
break
case 1:return A.G(q,r)}})
return A.H($async$N,r)},
K(a){var s,r=this.b
r===$&&A.ax()
s=a==null?this.a:a
if(!(s>=0&&s<r.length))return A.e(r,s)
return r[s]},
D(a,b){var s=0,r=A.I(t.H),q=this,p,o,n,m,l
var $async$D=A.J(function(c,d){if(c===1)return A.F(d,r)
for(;;)switch(s){case 0:o=A.b(A.b(q.e.crypto).subtle)
n=q.d
m=n.w===B.q?"PBKDF2":"HKDF"
l=t.N
l=A.i(A.k(["name",m],l,l))
if(l==null)l=A.P(l)
p=t.m
s=4
return A.n(A.aj(A.eR(o,"importKey",["raw",a,l,!1,t.c.a(A.i(A.M(["deriveBits","deriveKey"],t.s)))],p),p),$async$D)
case 4:s=3
return A.n(q.J(d,n.b),$async$D)
case 3:s=2
return A.n(q.L(d,b),$async$D)
case 2:q.r=0
q.c=!0
return A.G(null,r)}})
return A.H($async$D,r)},
bd(a){return this.D(a,0)},
L(a,b){var s=0,r=A.I(t.H),q=this,p
var $async$L=A.J(function(c,d){if(c===1)return A.F(d,r)
for(;;)switch(s){case 0:$.w().j(B.a,"setKeySetFromMaterial: set new key, index: "+b,null,null)
if(b>=0){p=q.b
p===$&&A.ax()
q.a=B.h.af(b,p.length)}p=q.b
p===$&&A.ax()
B.d.v(p,q.a,a)
return A.G(null,r)}})
return A.H($async$L,r)},
J(a,b){var s=0,r=A.I(t.aS),q,p=this,o,n,m,l,k,j,i
var $async$J=A.J(function(c,d){if(c===1)return A.F(d,r)
for(;;)switch(s){case 0:n=A.fZ(A.h(A.b(a.algorithm).name),b)
m=A.b(A.b(p.e.crypto).subtle)
l=A.i(n)
if(l==null)l=A.P(l)
o=A.i(A.k(["name","AES-GCM","length",128],t.N,t.K))
if(o==null)o=A.P(o)
k=A
j=a
i=A
s=3
return A.n(A.aj(A.eR(m,"deriveKey",[l,a,o,!1,t.c.a(A.i(A.M(["encrypt","decrypt"],t.s)))],t.m),t.X),$async$J)
case 3:q=new k.b_(j,i.b(d))
s=1
break
case 1:return A.G(q,r)}})
return A.H($async$J,r)},
M(a,b){var s=0,r=A.I(t.p),q,p=this,o,n,m,l
var $async$M=A.J(function(c,d){if(c===1)return A.F(d,r)
for(;;)switch(s){case 0:o=A.fZ(p.d.w===B.q?"PBKDF2":"HKDF",b)
n=A.b(A.b(p.e.crypto).subtle)
m=A.i(o)
if(m==null)m=A.P(m)
l=A
s=3
return A.n(A.aj(A.b(n.deriveBits(m,a,256)),t.a),$async$M)
case 3:q=l.K(d,0,null)
s=1
break
case 1:return A.G(q,r)}})
return A.H($async$M,r)}}
A.dj.prototype={
bb(){var s=this
if(s.b==null)return
if(++s.d>s.a||Date.now()-s.c>2000)s.bc()},
bc(){this.a=this.d=0
this.b=null}}
A.eb.prototype={
$1(a){return t.j.a(a).c===this.a},
$S:1}
A.e5.prototype={
$1(a){return t.D.a(a).c===this.a},
$S:10}
A.ew.prototype={
$1(a){return t.j.a(a).c===this.a},
$S:1}
A.ex.prototype={
$1(a){return t.D.a(a).c===this.a},
$S:10}
A.eo.prototype={
$1(a){t.cH.a(a)
A.jC("["+a.d+"] "+a.a.a+": "+a.b)},
$S:25}
A.ep.prototype={
$1(a){var s,r,q,p,o,n,m,l,k,j,i,h,g=null
A.b(a)
s=$.w()
s.j(B.f,"Got onrtctransform event",g,g)
r=A.b(a.transformer)
r.handled=!0
q=A.b(r.options)
p=A.h(q.kind)
o=A.h(q.participantId)
n=A.h(q.trackId)
m=A.dY(q.codec)
l=A.h(q.msgType)
k=A.h(q.keyProviderId)
j=$.ai.i(0,k)
if(j==null){s.j(B.c,"KeyProvider not found for "+k,g,g)
return}i=A.h1(o,n,j)
s=A.b(r.readable)
h=A.b(r.writable)
i.Z(m==null?g:m,p,l,s,n,h)},
$S:11}
A.er.prototype={
$1(d3){var s=0,r=A.I(t.P),q,p=2,o=[],n,m,l,k,j,i,h,g,f,e,d,c,b,a,a0,a1,a2,a3,a4,a5,a6,a7,a8,a9,b0,b1,b2,b3,b4,b5,b6,b7,b8,b9,c0,c1,c2,c3,c4,c5,c6,c7,c8,c9,d0,d1,d2
var $async$$1=A.J(function(d4,d5){if(d4===1){o.push(d5)
s=p}for(;;)switch(s){case 0:c7=t.f.a(A.fY(d3.data))
c8=c7.i(0,"msgType")
c9=A.dY(c7.i(0,"msgId"))
d0=$.w()
d0.j(B.a,"Got message "+A.c(c8)+", msgId "+A.c(c9),null,null)
case 3:switch(c8){case"keyProviderInit":s=5
break
case"keyProviderDispose":s=6
break
case"enable":s=7
break
case"decode":s=8
break
case"encode":s=9
break
case"removeTransform":s=10
break
case"setKey":s=11
break
case"setSharedKey":s=12
break
case"ratchetKey":s=13
break
case"ratchetSharedKey":s=14
break
case"setKeyIndex":s=15
break
case"exportKey":s=16
break
case"exportSharedKey":s=17
break
case"setSifTrailer":s=18
break
case"updateCodec":s=19
break
case"dispose":s=20
break
case"dataCryptorEncrypt":s=21
break
case"dataCryptorDecrypt":s=22
break
case"dataCryptorDispose":s=23
break
default:s=24
break}break
case 5:a0=c7.i(0,"keyOptions")
a1=A.h(c7.i(0,"keyProviderId"))
a2=J.e6(a0)
a3=A.cK(a2.i(a0,"sharedKey"))
a4=new Uint8Array(A.at(B.n.I(A.h(a2.i(a0,"ratchetSalt")))))
a5=A.r(a2.i(a0,"ratchetWindowSize"))
a6=a2.i(a0,"failureTolerance")
a6=A.r(a6==null?-1:a6)
a7=a2.i(a0,"uncryptedMagicBytes")!=null?new Uint8Array(A.at(B.n.I(A.h(a2.i(a0,"uncryptedMagicBytes"))))):null
a8=a2.i(a0,"keyRingSize")
a8=A.r(a8==null?16:a8)
a9=a2.i(a0,"discardFrameWhenCryptorNotReady")
b0=new A.db(a3,a4,a5,a6,a7,a8,A.cK(a9==null?!1:a9),A.js(A.dX(a2.i(a0,"keyDerivationAlgorithm"))))
d0.j(B.a,"Init with keyProviderOptions:\n "+b0.k(0),null,null)
d0=v.G
a2=A.b(d0.self)
a3=t.N
a4=new Uint8Array(0)
$.ai.v(0,a1,new A.ci(a2,b0,A.br(a3,t.bW),a4))
A.b(d0.self).postMessage(A.i(A.k(["type","init","msgId",c9,"msgType","response"],a3,t.T)))
s=4
break
case 6:a1=A.h(c7.i(0,"keyProviderId"))
d0.j(B.a,"Dispose keyProvider "+a1,null,null)
$.ai.c0(0,a1)
A.b(v.G.self).postMessage(A.i(A.k(["type","dispose","msgId",c9,"msgType","response"],t.N,t.T)))
s=4
break
case 7:b1=A.cK(c7.i(0,"enabled"))
b2=A.h(c7.i(0,"trackId"))
a2=$.aU
a3=A.ah(a2)
a4=a3.h("aJ<1>")
b3=A.fb(new A.aJ(a2,a3.h("a0(1)").a(new A.eh(b2)),a4),a4.h("f.E"))
for(a2=b3.length,a3=""+b1,a4="Set enable "+a3+" for trackId ",a5="setEnabled["+a3+u.h,b4=0;b4<b3.length;b3.length===a2||(0,A.bf)(b3),++b4){k=b3[b4]
d0.j(B.a,a4+k.c,null,null)
if(k.w!==B.i){d0.j(B.f,a5,null,null)
k.w=B.m}d0.j(B.a,"setEnabled for "+A.c(k.b)+", enabled: "+a3,null,null)
k.r=b1}A.b(v.G.self).postMessage(A.i(A.k(["type","cryptorEnabled","enable",b1,"msgId",c9,"msgType","response"],t.N,t.X)))
s=4
break
case 8:case 9:b5=c7.i(0,"kind")
b6=A.cK(c7.i(0,"exist"))
n=A.h(c7.i(0,"participantId"))
b2=c7.i(0,"trackId")
b7=A.b(c7.i(0,"readableStream"))
b8=A.b(c7.i(0,"writableStream"))
a1=A.h(c7.i(0,"keyProviderId"))
d0.j(B.a,"SetupTransform for kind "+A.c(b5)+", trackId "+A.c(b2)+", participantId "+n+", "+J.eC(b7).k(0)+" "+J.eC(b8).k(0)+"}",null,null)
b9=$.ai.i(0,a1)
if(b9==null){d0.j(B.c,"KeyProvider not found for "+a1,null,null)
A.b(v.G.self).postMessage(A.i(A.k(["type","cryptorSetup","participantId",n,"trackId",b2,"exist",b6,"operation",c8,"error","KeyProvider not found","msgId",c9,"msgType","response"],t.N,t.z)))
s=1
break}A.h(b2)
k=A.h1(n,b2,b9)
A.h(c8)
s=25
return A.n(k.be(A.h(b5),c8,b7,b2,b8),$async$$1)
case 25:A.b(v.G.self).postMessage(A.i(A.k(["type","cryptorSetup","participantId",n,"trackId",b2,"exist",b6,"operation",c8,"msgId",c9,"msgType","response"],t.N,t.z)))
k.w=B.m
s=4
break
case 10:b2=A.h(c7.i(0,"trackId"))
d0.j(B.a,"Removing trackId "+b2,null,null)
A.jG(b2)
A.b(v.G.self).postMessage(A.i(A.k(["type","cryptorRemoved","trackId",b2,"msgId",c9,"msgType","response"],t.N,t.T)))
s=4
break
case 11:case 12:c0=new Uint8Array(A.at(B.n.I(A.h(c7.i(0,"key")))))
e=A.r(c7.i(0,"keyIndex"))
a1=A.h(c7.i(0,"keyProviderId"))
b9=$.ai.i(0,a1)
if(b9==null){d0.j(B.c,"KeyProvider not found for "+a1,null,null)
A.b(v.G.self).postMessage(A.i(A.k(["type","setKey","error","KeyProvider not found","msgId",c9,"msgType","response"],t.N,t.T)))
s=1
break}a2=b9.c.a
a3=""+e
s=a2?26:28
break
case 26:d0.j(B.a,"Set SharedKey keyIndex "+a3,null,null)
d0.j(B.f,"setting shared key",null,null)
b9.f=c0
b9.Y().D(c0,e)
s=27
break
case 28:n=A.h(c7.i(0,"participantId"))
d0.j(B.a,"Set key for participant "+n+", keyIndex "+a3,null,null)
s=29
return A.n(b9.G(n).D(c0,e),$async$$1)
case 29:case 27:A.b(v.G.self).postMessage(A.i(A.k(["type","setKey","participantId",c7.i(0,"participantId"),"sharedKey",a2,"keyIndex",e,"msgId",c9,"msgType","response"],t.N,t.z)))
s=4
break
case 13:case 14:e=c7.i(0,"keyIndex")
n=A.h(c7.i(0,"participantId"))
a1=A.h(c7.i(0,"keyProviderId"))
b9=$.ai.i(0,a1)
if(b9==null){d0.j(B.c,"KeyProvider not found for "+a1,null,null)
A.b(v.G.self).postMessage(A.i(A.k(["type","setKey","error","KeyProvider not found","msgId",c9,"msgType","response"],t.N,t.T)))
s=1
break}a2=b9.c.a
s=a2?30:32
break
case 30:d0.j(B.a,"RatchetKey for SharedKey, keyIndex "+A.c(e),null,null)
s=33
return A.n(b9.Y().E(A.dX(e)),$async$$1)
case 33:c1=d5
s=31
break
case 32:d0.j(B.a,"RatchetKey for participant "+n+", keyIndex "+A.c(e),null,null)
s=34
return A.n(b9.G(n).E(A.dX(e)),$async$$1)
case 34:c1=d5
case 31:d0=A.b(v.G.self)
a3=c1!=null?B.v.I(t.B.h("ay.S").a(c1)):""
d0.postMessage(A.i(A.k(["type","ratchetKey","sharedKey",a2,"participantId",n,"newKey",a3,"keyIndex",e,"msgId",c9,"msgType","response"],t.N,t.z)))
s=4
break
case 15:e=c7.i(0,"index")
b2=A.h(c7.i(0,"trackId"))
d0.j(B.a,"Setup key index for track "+b2,null,null)
a2=$.aU
a3=A.ah(a2)
a4=a3.h("aJ<1>")
b3=A.fb(new A.aJ(a2,a3.h("a0(1)").a(new A.ei(b2)),a4),a4.h("f.E"))
for(a2=b3.length,b4=0;b4<b3.length;b3.length===a2||(0,A.bf)(b3),++b4){c2=b3[b4]
d0.j(B.a,"Set keyIndex for trackId "+c2.c,null,null)
A.r(e)
if(c2.w!==B.i){d0.j(B.f,"setKeyIndex: lastError != CryptorError.kOk, reset state to kNew",null,null)
c2.w=B.m}d0.j(B.a,"setKeyIndex for "+A.c(c2.b)+", newIndex: "+e,null,null)
c2.x=e}A.b(v.G.self).postMessage(A.i(A.k(["type","setKeyIndex","keyIndex",e,"msgId",c9,"msgType","response"],t.N,t.z)))
s=4
break
case 16:case 17:e=A.r(c7.i(0,"keyIndex"))
n=A.h(c7.i(0,"participantId"))
a1=A.h(c7.i(0,"keyProviderId"))
b9=$.ai.i(0,a1)
if(b9==null){d0.j(B.c,"KeyProvider not found for "+a1,null,null)
A.b(v.G.self).postMessage(A.i(A.k(["type","setKey","error","KeyProvider not found","msgId",c9,"msgType","response"],t.N,t.T)))
s=1
break}a2=""+e
s=b9.c.a?35:37
break
case 35:d0.j(B.a,"Export SharedKey keyIndex "+a2,null,null)
s=38
return A.n(b9.Y().W(e),$async$$1)
case 38:c0=d5
s=36
break
case 37:d0.j(B.a,"Export key for participant "+n+", keyIndex "+a2,null,null)
s=39
return A.n(b9.G(n).W(e),$async$$1)
case 39:c0=d5
case 36:d0=A.b(v.G.self)
a2=c0!=null?B.v.I(t.B.h("ay.S").a(c0)):""
d0.postMessage(A.i(A.k(["type","exportKey","participantId",n,"keyIndex",e,"exportedKey",a2,"msgId",c9,"msgType","response"],t.N,t.X)))
s=4
break
case 18:c3=new Uint8Array(A.at(B.n.I(A.h(c7.i(0,"sifTrailer")))))
a1=A.h(c7.i(0,"keyProviderId"))
b9=$.ai.i(0,a1)
if(b9==null){d0.j(B.c,"KeyProvider not found for "+a1,null,null)
A.b(v.G.self).postMessage(A.i(A.k(["type","setKey","error","KeyProvider not found","msgId",c9,"msgType","response"],t.N,t.T)))
s=1
break}b9.c.e=c3
d0.j(B.a,"SetSifTrailer = "+A.c(c3),null,null)
for(a2=$.aU,a3=a2.length,b4=0;b4<a2.length;a2.length===a3||(0,A.bf)(a2),++b4){c2=a2[b4]
d0.j(B.a,"setSifTrailer for "+A.c(c2.b)+", magicBytes: "+A.c(c3),null,null)
c2.e.d.e=c3}A.b(v.G.self).postMessage(A.i(A.k(["type","setSifTrailer","msgId",c9,"msgType","response"],t.N,t.T)))
s=4
break
case 19:c4=A.h(c7.i(0,"codec"))
b2=A.h(c7.i(0,"trackId"))
d0.j(B.a,"Update codec for trackId "+b2+", codec "+c4,null,null)
k=A.aB($.aU,new A.ej(b2),t.j)
if(k!=null){if(k.w!==B.i){d0.j(B.f,"updateCodec["+c4+u.h,null,null)
k.w=B.m}d0.j(B.a,"updateCodec for "+A.c(k.b)+", codec: "+c4,null,null)
k.d=c4}A.b(v.G.self).postMessage(A.i(A.k(["type","updateCodec","msgId",c9,"msgType","response"],t.N,t.T)))
s=4
break
case 20:b2=A.h(c7.i(0,"trackId"))
d0.j(B.a,"Dispose for trackId "+b2,null,null)
k=A.aB($.aU,new A.ek(b2),t.j)
d0=v.G
a2=t.N
a3=t.T
if(k!=null){k.w=B.M
A.b(d0.self).postMessage(A.i(A.k(["type","cryptorDispose","participantId",k.b,"trackId",b2,"msgId",c9,"msgType","response"],a2,a3)))}else A.b(d0.self).postMessage(A.i(A.k(["type","cryptorDispose","error","cryptor not found","msgId",c9,"msgType","response"],a2,a3)))
s=4
break
case 21:n=A.h(c7.i(0,"participantId"))
m=t.p.a(c7.i(0,"data"))
e=A.r(c7.i(0,"keyIndex"))
l=A.h(c7.i(0,"dataCryptorId"))
c5=A.h(c7.i(0,"algorithm"))
if(A.aB(B.B,new A.el(c5),t.b)==null){A.b(v.G.self).postMessage(A.i(A.k(["type","dataCryptorEncrypt","error","algorithm not found","msgId",c9,"msgType","response"],t.N,t.T)))
s=1
break}d0.j(B.a,"Encrypt for dataCryptorId "+A.c(l)+", participantId "+A.c(n)+", keyIndex "+e+", data length "+J.aV(m)+", algorithm "+c5,null,null)
a1=A.h(c7.i(0,"keyProviderId"))
b9=$.ai.i(0,a1)
if(b9==null){d0.j(B.c,"KeyProvider not found for "+a1,null,null)
A.b(v.G.self).postMessage(A.i(A.k(["type","dataCryptorEncrypt","error","KeyProvider not found","msgId",c9,"msgType","response"],t.N,t.T)))
s=1
break}k=A.h_(n,l,b9)
p=41
s=44
return A.n(k.ac(k.d,m),$async$$1)
case 44:j=d5
A.b(v.G.self).postMessage(A.i(A.k(["type","dataCryptorEncrypt","participantId",n,"dataCryptorId",l,"data",j.a,"keyIndex",j.b,"iv",j.c,"msgId",c9,"msgType","response"],t.N,t.X)))
p=2
s=43
break
case 41:p=40
d1=o.pop()
i=A.N(d1)
$.w().j(B.c,"Error encrypting data: "+A.c(i),null,null)
A.b(v.G.self).postMessage(A.i(A.k(["type","dataCryptorEncrypt","error",J.Z(i),"msgId",c9,"msgType","response"],t.N,t.T)))
s=43
break
case 40:s=2
break
case 43:s=4
break
case 22:h=A.h(c7.i(0,"participantId"))
a2=t.p
g=a2.a(c7.i(0,"data"))
f=a2.a(c7.i(0,"iv"))
e=A.r(c7.i(0,"keyIndex"))
d=A.h(c7.i(0,"dataCryptorId"))
c5=A.h(c7.i(0,"algorithm"))
if(A.aB(B.B,new A.em(c5),t.b)==null){A.b(v.G.self).postMessage(A.i(A.k(["type","dataCryptorDecrypt","error","algorithm not found","msgId",c9,"msgType","response"],t.N,t.T)))
s=1
break}d0.j(B.a,"Decrypt for dataCryptorId "+A.c(d)+", participantId "+A.c(h)+", keyIndex "+A.c(e)+", data length "+J.aV(g)+", algorithm "+c5,null,null)
a1=A.h(c7.i(0,"keyProviderId"))
b9=$.ai.i(0,a1)
if(b9==null){d0.j(B.c,"KeyProvider not found for "+a1,null,null)
A.b(v.G.self).postMessage(A.i(A.k(["type","dataCryptorDecrypt","error","KeyProvider not found","msgId",c9,"msgType","response"],t.N,t.T)))
s=1
break}c=A.h_(h,d,b9)
p=46
s=49
return A.n(c.U(c.d,new A.bk(g,e,f)),$async$$1)
case 49:b=d5
A.b(v.G.self).postMessage(A.i(A.k(["type","dataCryptorDecrypt","participantId",h,"dataCryptorId",d,"data",b,"msgId",c9,"msgType","response"],t.N,t.X)))
p=2
s=48
break
case 46:p=45
d2=o.pop()
a=A.N(d2)
$.w().j(B.c,"Error decrypting data: "+A.c(a),null,null)
A.b(v.G.self).postMessage(A.i(A.k(["type","dataCryptorDecrypt","error",J.Z(a),"msgId",c9,"msgType","response"],t.N,t.T)))
s=48
break
case 45:s=2
break
case 48:s=4
break
case 23:l=A.h(c7.i(0,"dataCryptorId"))
d0.j(B.a,"Dispose for dataCryptorId "+l,null,null)
A.jH(l)
A.b(v.G.self).postMessage(A.i(A.k(["type","dataCryptorDispose","dataCryptorId",l,"msgId",c9,"msgType","response"],t.N,t.T)))
s=4
break
case 24:d0.j(B.c,"Unknown message kind "+c7.k(0),null,null)
case 4:case 1:return A.G(q,r)
case 2:return A.F(o.at(-1),r)}})
return A.H($async$$1,r)},
$S:26}
A.eh.prototype={
$1(a){return t.j.a(a).c===this.a},
$S:1}
A.ei.prototype={
$1(a){return t.j.a(a).c===this.a},
$S:1}
A.ej.prototype={
$1(a){return t.j.a(a).c===this.a},
$S:1}
A.ek.prototype={
$1(a){return t.j.a(a).c===this.a},
$S:1}
A.el.prototype={
$1(a){return t.b.a(a).b===this.a},
$S:12}
A.em.prototype={
$1(a){return t.b.a(a).b===this.a},
$S:12}
A.eq.prototype={
$1(a){this.a.$1(A.b(a))},
$S:11}
A.ao.prototype={
F(a,b){if(b==null)return!1
return b instanceof A.ao&&this.b===b.b},
gu(a){return this.b},
k(a){return this.a}}
A.aG.prototype={
k(a){return"["+this.a.a+"] "+this.d+": "+this.b}}
A.b0.prototype={
gb7(){var s=this.b,r=s==null?null:s.a.length!==0,q=this.a
return r===!0?s.gb7()+"."+q:q},
gbX(){var s,r
if(this.b==null){s=this.c
s.toString
r=s}else{s=$.cM().c
s.toString
r=s}return r},
j(a,b,c,d){var s,r=this,q=a.b
if(q>=r.gbX().b){if(q>=2000){A.fn()
a.k(0)}q=r.gb7()
Date.now()
$.fd=$.fd+1
s=new A.aG(a,b,q)
if(r.b==null)r.b0(s)
else $.cM().b0(s)}},
aY(){if(this.b==null){var s=this.f
if(s==null)s=this.f=new A.bV(null,null,t.W)
return new A.b5(s,A.L(s).h("b5<1>"))}else return $.cM().aY()},
b0(a){var s=this.f
if(s!=null){A.L(s).c.a(a)
if(!s.gao())A.Y(s.ag())
s.a7(a)}return null}}
A.de.prototype={
$0(){var s,r,q,p=this.a
if(B.j.bg(p,"."))A.Y(A.a9("name shouldn't start with a '.'",null))
if(B.j.bS(p,"."))A.Y(A.a9("name shouldn't end with a '.'",null))
s=B.j.bW(p,".")
if(s===-1)r=p!==""?A.dd(""):null
else{r=A.dd(B.j.a_(p,0,s))
p=B.j.aO(p,s+1)}q=new A.b0(p,r,A.br(t.N,t.I))
if(r==null)q.c=B.f
else r.d.v(0,p,q)
return q},
$S:27}
A.ak.prototype={
ak(){return"Algorithm."+this.b}}
A.en.prototype={
$1(a){return B.d.t($.iH,A.b(A.b(a).transformer))},
$S:28};(function aliases(){var s=J.an.prototype
s.bh=s.k
s=A.aK.prototype
s.bi=s.ag})();(function installTearOffs(){var s=hunkHelpers._static_1,r=hunkHelpers._static_0,q=hunkHelpers._static_2,p=hunkHelpers._instance_2u,o=hunkHelpers._instance_0u
s(A,"je","i_",5)
s(A,"jf","i0",5)
s(A,"jg","i1",5)
r(A,"fW","j7",0)
q(A,"ji","j0",8)
r(A,"jh","j_",0)
p(A.B.prototype,"gbp","bq",8)
o(A.b7.prototype,"gby","bz",0)
var n
p(n=A.am.prototype,"gbP","ab",9)
p(n,"gbL","T",9)})();(function inheritance(){var s=hunkHelpers.mixin,r=hunkHelpers.inherit,q=hunkHelpers.inheritMany
r(A.j,null)
q(A.j,[A.eF,J.p,A.bC,J.bh,A.b6,A.x,A.di,A.f,A.aF,A.bt,A.bH,A.O,A.dn,A.dh,A.bl,A.bU,A.al,A.aH,A.dc,A.bp,A.cJ,A.a4,A.cF,A.dT,A.dR,A.cB,A.Q,A.b3,A.ag,A.aK,A.cD,A.aL,A.B,A.cC,A.bM,A.cG,A.b7,A.cH,A.dt,A.bP,A.v,A.ay,A.c8,A.dA,A.dz,A.c9,A.dB,A.cq,A.bD,A.dC,A.cY,A.z,A.cI,A.cw,A.dg,A.dN,A.bk,A.az,A.d2,A.am,A.db,A.ci,A.b_,A.cr,A.dj,A.ao,A.aG,A.b0])
q(J.p,[J.cd,J.bn,J.y,J.aC,J.aD,J.cf,J.aZ])
q(J.y,[J.an,J.A,A.ap,A.bx])
q(J.an,[J.cs,J.bE,J.S])
r(J.cc,A.bC)
r(J.da,J.A)
q(J.cf,[J.bm,J.ce])
q(A.x,[A.bo,A.ae,A.cg,A.cA,A.cu,A.cE,A.c2,A.a3,A.bF,A.cz,A.aI,A.c7])
q(A.f,[A.m,A.ab,A.aJ])
q(A.m,[A.aa,A.bq,A.bO])
r(A.bj,A.ab)
r(A.ac,A.aa)
r(A.bA,A.ae)
q(A.al,[A.c5,A.c6,A.cx,A.ec,A.ee,A.dw,A.dv,A.dZ,A.dQ,A.dL,A.dl,A.d3,A.eg,A.eu,A.ev,A.e3,A.d0,A.eb,A.e5,A.ew,A.ex,A.eo,A.ep,A.er,A.eh,A.ei,A.ej,A.ek,A.el,A.em,A.eq,A.en])
q(A.cx,[A.cv,A.aW])
q(A.aH,[A.aE,A.bN])
q(A.c6,[A.ed,A.e_,A.e2,A.dM,A.df,A.d5,A.d4,A.d1])
r(A.b1,A.ap)
q(A.bx,[A.bu,A.E])
q(A.E,[A.bQ,A.bS])
r(A.bR,A.bQ)
r(A.bv,A.bR)
r(A.bT,A.bS)
r(A.bw,A.bT)
q(A.bv,[A.cj,A.ck])
q(A.bw,[A.cl,A.cm,A.cn,A.co,A.cp,A.by,A.bz])
r(A.bW,A.cE)
q(A.c5,[A.dx,A.dy,A.dS,A.dD,A.dH,A.dG,A.dF,A.dE,A.dK,A.dJ,A.dI,A.dm,A.dP,A.du,A.e1,A.cT,A.cU,A.cZ,A.d_,A.de])
r(A.b9,A.b3)
r(A.bJ,A.b9)
r(A.b5,A.bJ)
r(A.bK,A.ag)
r(A.aq,A.bK)
r(A.bV,A.aK)
r(A.bI,A.cD)
r(A.bL,A.bM)
r(A.b8,A.bN)
r(A.c4,A.ay)
q(A.c8,[A.cS,A.cR])
q(A.a3,[A.b2,A.cb])
q(A.dB,[A.a5,A.ch,A.ak])
s(A.bQ,A.v)
s(A.bR,A.O)
s(A.bS,A.v)
s(A.bT,A.O)})()
var v={G:typeof self!="undefined"?self:globalThis,typeUniverse:{eC:new Map(),tR:{},eT:{},tPV:{},sEA:[]},mangledGlobalNames:{a:"int",o:"double",aT:"num",a8:"String",a0:"bool",z:"Null",t:"List",j:"Object",bs:"Map",l:"JSObject"},mangledNames:{},types:["~()","a0(am)","R<~>()","~(@)","j?(j?)","~(~())","z(@)","z()","~(j,V)","R<~>(l,l)","a0(az)","z(l)","a0(ak)","@(@)","@(@,a8)","@(a8)","z(~())","z(@,V)","~(a,@)","z(j,V)","~(j?,j?)","z(S,S)","j(j,V)","l(l,l)","z(~)","~(aG)","R<z>(l)","b0()","~(l)"],interceptorsByTag:null,leafTags:null,arrayRti:Symbol("$ti")}
A.io(v.typeUniverse,JSON.parse('{"S":"an","cs":"an","bE":"an","jL":"ap","cd":{"p":[],"a0":[],"q":[]},"bn":{"p":[],"z":[],"q":[]},"y":{"p":[],"l":[]},"an":{"y":[],"p":[],"l":[]},"aC":{"p":[]},"aD":{"p":[]},"A":{"t":["1"],"y":[],"m":["1"],"p":[],"l":[],"f":["1"]},"cc":{"bC":[]},"da":{"A":["1"],"t":["1"],"y":[],"m":["1"],"p":[],"l":[],"f":["1"]},"bh":{"a7":["1"]},"cf":{"o":[],"aT":[],"p":[]},"bm":{"o":[],"a":[],"aT":[],"p":[],"q":[]},"ce":{"o":[],"aT":[],"p":[],"q":[]},"aZ":{"a8":[],"p":[],"fh":[],"q":[]},"b6":{"hr":[]},"bo":{"x":[]},"m":{"f":["1"]},"aa":{"m":["1"],"f":["1"]},"aF":{"a7":["1"]},"ab":{"f":["2"],"f.E":"2"},"bj":{"ab":["1","2"],"m":["2"],"f":["2"],"f.E":"2"},"bt":{"a7":["2"]},"ac":{"aa":["2"],"m":["2"],"f":["2"],"f.E":"2","aa.E":"2"},"aJ":{"f":["1"],"f.E":"1"},"bH":{"a7":["1"]},"bA":{"ae":[],"x":[]},"cg":{"x":[]},"cA":{"x":[]},"bU":{"V":[]},"al":{"aA":[]},"c5":{"aA":[]},"c6":{"aA":[]},"cx":{"aA":[]},"cv":{"aA":[]},"aW":{"aA":[]},"cu":{"x":[]},"aE":{"aH":["1","2"],"fa":["1","2"],"bs":["1","2"]},"bq":{"m":["1"],"f":["1"],"f.E":"1"},"bp":{"a7":["1"]},"b1":{"ap":[],"y":[],"p":[],"l":[],"bi":[],"q":[]},"ap":{"y":[],"p":[],"l":[],"bi":[],"q":[]},"bx":{"y":[],"p":[],"l":[]},"cJ":{"bi":[]},"bu":{"y":[],"eE":[],"p":[],"l":[],"q":[]},"E":{"T":["1"],"y":[],"p":[],"l":[]},"bv":{"v":["o"],"E":["o"],"t":["o"],"T":["o"],"y":[],"m":["o"],"p":[],"l":[],"f":["o"],"O":["o"]},"bw":{"v":["a"],"E":["a"],"t":["a"],"T":["a"],"y":[],"m":["a"],"p":[],"l":[],"f":["a"],"O":["a"]},"cj":{"cW":[],"v":["o"],"E":["o"],"t":["o"],"T":["o"],"y":[],"m":["o"],"p":[],"l":[],"f":["o"],"O":["o"],"q":[],"v.E":"o"},"ck":{"cX":[],"v":["o"],"E":["o"],"t":["o"],"T":["o"],"y":[],"m":["o"],"p":[],"l":[],"f":["o"],"O":["o"],"q":[],"v.E":"o"},"cl":{"d6":[],"v":["a"],"E":["a"],"t":["a"],"T":["a"],"y":[],"m":["a"],"p":[],"l":[],"f":["a"],"O":["a"],"q":[],"v.E":"a"},"cm":{"d7":[],"v":["a"],"E":["a"],"t":["a"],"T":["a"],"y":[],"m":["a"],"p":[],"l":[],"f":["a"],"O":["a"],"q":[],"v.E":"a"},"cn":{"d8":[],"v":["a"],"E":["a"],"t":["a"],"T":["a"],"y":[],"m":["a"],"p":[],"l":[],"f":["a"],"O":["a"],"q":[],"v.E":"a"},"co":{"dq":[],"v":["a"],"E":["a"],"t":["a"],"T":["a"],"y":[],"m":["a"],"p":[],"l":[],"f":["a"],"O":["a"],"q":[],"v.E":"a"},"cp":{"dr":[],"v":["a"],"E":["a"],"t":["a"],"T":["a"],"y":[],"m":["a"],"p":[],"l":[],"f":["a"],"O":["a"],"q":[],"v.E":"a"},"by":{"ds":[],"v":["a"],"E":["a"],"t":["a"],"T":["a"],"y":[],"m":["a"],"p":[],"l":[],"f":["a"],"O":["a"],"q":[],"v.E":"a"},"bz":{"cy":[],"v":["a"],"E":["a"],"t":["a"],"T":["a"],"y":[],"m":["a"],"p":[],"l":[],"f":["a"],"O":["a"],"q":[],"v.E":"a"},"cE":{"x":[]},"bW":{"ae":[],"x":[]},"ag":{"b4":["1"],"ar":["1"]},"Q":{"x":[]},"b5":{"bJ":["1"],"b9":["1"],"b3":["1"]},"aq":{"bK":["1"],"ag":["1"],"b4":["1"],"ar":["1"]},"aK":{"fo":["1"],"fz":["1"],"ar":["1"]},"bV":{"aK":["1"],"fo":["1"],"fz":["1"],"ar":["1"]},"bI":{"cD":["1"]},"B":{"R":["1"]},"bJ":{"b9":["1"],"b3":["1"]},"bK":{"ag":["1"],"b4":["1"],"ar":["1"]},"b9":{"b3":["1"]},"bL":{"bM":["1"]},"b7":{"b4":["1"]},"bN":{"aH":["1","2"],"bs":["1","2"]},"b8":{"bN":["1","2"],"aH":["1","2"],"bs":["1","2"]},"bO":{"m":["1"],"f":["1"],"f.E":"1"},"bP":{"a7":["1"]},"aH":{"bs":["1","2"]},"c4":{"ay":["t<a>","a8"],"ay.S":"t<a>"},"o":{"aT":[]},"a":{"aT":[]},"t":{"m":["1"],"f":["1"]},"a8":{"fh":[]},"c2":{"x":[]},"ae":{"x":[]},"a3":{"x":[]},"b2":{"x":[]},"cb":{"x":[]},"bF":{"x":[]},"cz":{"x":[]},"aI":{"x":[]},"c7":{"x":[]},"cq":{"x":[]},"bD":{"x":[]},"cI":{"V":[]},"d8":{"t":["a"],"m":["a"],"f":["a"]},"cy":{"t":["a"],"m":["a"],"f":["a"]},"ds":{"t":["a"],"m":["a"],"f":["a"]},"d6":{"t":["a"],"m":["a"],"f":["a"]},"dq":{"t":["a"],"m":["a"],"f":["a"]},"d7":{"t":["a"],"m":["a"],"f":["a"]},"dr":{"t":["a"],"m":["a"],"f":["a"]},"cW":{"t":["o"],"m":["o"],"f":["o"]},"cX":{"t":["o"],"m":["o"],"f":["o"]}}'))
A.im(v.typeUniverse,JSON.parse('{"m":1,"E":1,"bM":1,"c8":2}'))
var u={o:"Cannot fire new event. Controller is already firing an event",c:"Error handler must accept one Object or one Object and a StackTrace as arguments, and return a value of the returned future's type",r:"[decodeFunction] decryption failed even after ratchting",u:"[ratchedKeyInternal] cannot ratchet anymore",h:"]: lastError != CryptorError.kOk, reset state to kNew",f:"decodeFunction: decryption success, buffer length ",D:"decodeFunction::decryptFrameInternal: decrypted: ",E:"decodeFunction::decryptFrameInternal: ratchetKey: decryption ok, newState: kKeyRatcheted"}
var t=(function rtii(){var s=A.aQ
return{h:s("@<~>"),b:s("ak"),n:s("Q"),B:s("c4"),J:s("bi"),V:s("eE"),D:s("az"),d:s("m<@>"),C:s("x"),G:s("cW"),r:s("cX"),j:s("am"),Z:s("aA"),O:s("d6"),k:s("d7"),U:s("d8"),w:s("p"),R:s("f<@>"),x:s("f<a>"),s:s("A<a8>"),q:s("A<@>"),t:s("A<a>"),c:s("A<j?>"),u:s("bn"),m:s("l"),g:s("S"),da:s("T<@>"),e:s("y"),aS:s("b_"),cK:s("t<@>"),L:s("t<a>"),bG:s("t<b_?>"),cH:s("aG"),I:s("b0"),f:s("bs<@,@>"),a:s("b1"),P:s("z"),K:s("j"),bW:s("cr"),cY:s("jN"),l:s("V"),N:s("a8"),a4:s("q"),b7:s("ae"),c0:s("dq"),bk:s("dr"),ca:s("ds"),p:s("cy"),cr:s("bE"),_:s("B<@>"),aQ:s("B<a>"),A:s("b8<j?,j?>"),W:s("bV<aG>"),y:s("a0"),c1:s("a0(j)"),i:s("o"),z:s("@"),bd:s("@()"),v:s("@(j)"),Q:s("@(j,V)"),S:s("a"),a5:s("bk?"),bc:s("R<z>?"),b1:s("l?"),aF:s("b_?"),X:s("j?"),T:s("a8?"),E:s("cy?"),F:s("aL<@,@>?"),cG:s("a0?"),dd:s("o?"),a3:s("a?"),ae:s("aT?"),Y:s("~()?"),o:s("aT"),H:s("~"),M:s("~()"),bo:s("~(j)"),aD:s("~(j,V)"),bb:s("~(a,@)")}})();(function constants(){var s=hunkHelpers.makeConstList
B.N=J.p.prototype
B.d=J.A.prototype
B.h=J.bm.prototype
B.j=J.aZ.prototype
B.O=J.S.prototype
B.P=J.y.prototype
B.t=A.bu.prototype
B.e=A.bz.prototype
B.C=J.cs.prototype
B.u=J.bE.prototype
B.n=new A.cR()
B.v=new A.cS()
B.w=function getTagFallback(o) {
  var s = Object.prototype.toString.call(o);
  return s.substring(8, s.length - 1);
}
B.F=function() {
  var toStringFunction = Object.prototype.toString;
  function getTag(o) {
    var s = toStringFunction.call(o);
    return s.substring(8, s.length - 1);
  }
  function getUnknownTag(object, tag) {
    if (/^HTML[A-Z].*Element$/.test(tag)) {
      var name = toStringFunction.call(object);
      if (name == "[object Object]") return null;
      return "HTMLElement";
    }
  }
  function getUnknownTagGenericBrowser(object, tag) {
    if (object instanceof HTMLElement) return "HTMLElement";
    return getUnknownTag(object, tag);
  }
  function prototypeForTag(tag) {
    if (typeof window == "undefined") return null;
    if (typeof window[tag] == "undefined") return null;
    var constructor = window[tag];
    if (typeof constructor != "function") return null;
    return constructor.prototype;
  }
  function discriminator(tag) { return null; }
  var isBrowser = typeof HTMLElement == "function";
  return {
    getTag: getTag,
    getUnknownTag: isBrowser ? getUnknownTagGenericBrowser : getUnknownTag,
    prototypeForTag: prototypeForTag,
    discriminator: discriminator };
}
B.K=function(getTagFallback) {
  return function(hooks) {
    if (typeof navigator != "object") return hooks;
    var userAgent = navigator.userAgent;
    if (typeof userAgent != "string") return hooks;
    if (userAgent.indexOf("DumpRenderTree") >= 0) return hooks;
    if (userAgent.indexOf("Chrome") >= 0) {
      function confirm(p) {
        return typeof window == "object" && window[p] && window[p].name == p;
      }
      if (confirm("Window") && confirm("HTMLElement")) return hooks;
    }
    hooks.getTag = getTagFallback;
  };
}
B.G=function(hooks) {
  if (typeof dartExperimentalFixupGetTag != "function") return hooks;
  hooks.getTag = dartExperimentalFixupGetTag(hooks.getTag);
}
B.J=function(hooks) {
  if (typeof navigator != "object") return hooks;
  var userAgent = navigator.userAgent;
  if (typeof userAgent != "string") return hooks;
  if (userAgent.indexOf("Firefox") == -1) return hooks;
  var getTag = hooks.getTag;
  var quickMap = {
    "BeforeUnloadEvent": "Event",
    "DataTransfer": "Clipboard",
    "GeoGeolocation": "Geolocation",
    "Location": "!Location",
    "WorkerMessageEvent": "MessageEvent",
    "XMLDocument": "!Document"};
  function getTagFirefox(o) {
    var tag = getTag(o);
    return quickMap[tag] || tag;
  }
  hooks.getTag = getTagFirefox;
}
B.I=function(hooks) {
  if (typeof navigator != "object") return hooks;
  var userAgent = navigator.userAgent;
  if (typeof userAgent != "string") return hooks;
  if (userAgent.indexOf("Trident/") == -1) return hooks;
  var getTag = hooks.getTag;
  var quickMap = {
    "BeforeUnloadEvent": "Event",
    "DataTransfer": "Clipboard",
    "HTMLDDElement": "HTMLElement",
    "HTMLDTElement": "HTMLElement",
    "HTMLPhraseElement": "HTMLElement",
    "Position": "Geoposition"
  };
  function getTagIE(o) {
    var tag = getTag(o);
    var newTag = quickMap[tag];
    if (newTag) return newTag;
    if (tag == "Object") {
      if (window.DataView && (o instanceof window.DataView)) return "DataView";
    }
    return tag;
  }
  function prototypeForTagIE(tag) {
    var constructor = window[tag];
    if (constructor == null) return null;
    return constructor.prototype;
  }
  hooks.getTag = getTagIE;
  hooks.prototypeForTag = prototypeForTagIE;
}
B.H=function(hooks) {
  var getTag = hooks.getTag;
  var prototypeForTag = hooks.prototypeForTag;
  function getTagFixed(o) {
    var tag = getTag(o);
    if (tag == "Document") {
      if (!!o.xmlVersion) return "!Document";
      return "!HTMLDocument";
    }
    return tag;
  }
  function prototypeForTagFixed(tag) {
    if (tag == "Document") return null;
    return prototypeForTag(tag);
  }
  hooks.getTag = getTagFixed;
  hooks.prototypeForTag = prototypeForTagFixed;
}
B.x=function(hooks) { return hooks; }

B.L=new A.cq()
B.a3=new A.di()
B.l=new A.dt()
B.o=new A.cI()
B.m=new A.a5(0,"kNew")
B.i=new A.a5(1,"kOk")
B.y=new A.a5(2,"kDecryptError")
B.z=new A.a5(3,"kEncryptError")
B.p=new A.a5(5,"kMissingKey")
B.A=new A.a5(6,"kKeyRatcheted")
B.r=new A.a5(7,"kInternalError")
B.M=new A.a5(8,"kDisposed")
B.q=new A.ch(0,"kPBKDF2")
B.Q=new A.ch(1,"kHKDF")
B.a=new A.ao("CONFIG",700)
B.b=new A.ao("FINER",400)
B.k=new A.ao("FINE",500)
B.f=new A.ao("INFO",800)
B.c=new A.ao("WARNING",900)
B.D=new A.ak(0,"kAesGcm")
B.E=new A.ak(1,"kAesCbc")
B.B=s([B.D,B.E],A.aQ("A<ak>"))
B.R=A.a2("bi")
B.S=A.a2("eE")
B.T=A.a2("cW")
B.U=A.a2("cX")
B.V=A.a2("d6")
B.W=A.a2("d7")
B.X=A.a2("d8")
B.Y=A.a2("l")
B.Z=A.a2("j")
B.a_=A.a2("dq")
B.a0=A.a2("dr")
B.a1=A.a2("ds")
B.a2=A.a2("cy")})();(function staticFields(){$.dO=null
$.X=A.M([],A.aQ("A<j>"))
$.fi=null
$.f5=null
$.f4=null
$.h0=null
$.fV=null
$.h3=null
$.e4=null
$.ef=null
$.eU=null
$.ba=null
$.c_=null
$.c0=null
$.eP=!1
$.u=B.l
$.aU=A.M([],A.aQ("A<am>"))
$.eY=A.M([],A.aQ("A<az>"))
$.ai=A.br(t.N,A.aQ("ci"))
$.fd=0
$.hG=A.br(t.N,t.I)
$.iH=A.M([],A.aQ("A<l>"))})();(function lazyInitializers(){var s=hunkHelpers.lazyFinal
s($,"jJ","h7",()=>A.e9("_$dart_dartClosure"))
s($,"jI","ey",()=>A.e9("_$dart_dartClosure_dartJSInterop"))
s($,"k1","cN",()=>A.ff(0))
s($,"k4","hm",()=>A.M([new J.cc()],A.aQ("A<bC>")))
s($,"jP","h8",()=>A.af(A.dp({
toString:function(){return"$receiver$"}})))
s($,"jQ","h9",()=>A.af(A.dp({$method$:null,
toString:function(){return"$receiver$"}})))
s($,"jR","ha",()=>A.af(A.dp(null)))
s($,"jS","hb",()=>A.af(function(){var $argumentsExpr$="$arguments$"
try{null.$method$($argumentsExpr$)}catch(r){return r.message}}()))
s($,"jV","he",()=>A.af(A.dp(void 0)))
s($,"jW","hf",()=>A.af(function(){var $argumentsExpr$="$arguments$"
try{(void 0).$method$($argumentsExpr$)}catch(r){return r.message}}()))
s($,"jU","hd",()=>A.af(A.fr(null)))
s($,"jT","hc",()=>A.af(function(){try{null.$method$}catch(r){return r.message}}()))
s($,"jY","hh",()=>A.af(A.fr(void 0)))
s($,"jX","hg",()=>A.af(function(){try{(void 0).$method$}catch(r){return r.message}}()))
s($,"jZ","eZ",()=>A.hZ())
s($,"k0","hj",()=>new Int8Array(A.at(A.M([-2,-2,-2,-2,-2,-2,-2,-2,-2,-2,-2,-2,-2,-2,-2,-2,-2,-2,-2,-2,-2,-2,-2,-2,-2,-2,-2,-2,-2,-2,-2,-2,-2,-2,-2,-2,-2,-1,-2,-2,-2,-2,-2,62,-2,62,-2,63,52,53,54,55,56,57,58,59,60,61,-2,-2,-2,-1,-2,-2,-2,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,-2,-2,-2,-2,63,-2,26,27,28,29,30,31,32,33,34,35,36,37,38,39,40,41,42,43,44,45,46,47,48,49,50,51,-2,-2,-2,-2,-2],t.t))))
s($,"k_","hi",()=>A.ff(0))
s($,"k2","hk",()=>A.et(B.Z))
s($,"k3","hl",()=>Symbol("jsBoxedDartObjectProperty"))
s($,"jM","ez",()=>{var r=new A.dN(A.hI(8))
r.bj()
return r})
s($,"k6","w",()=>A.dd("E2EE.Worker"))
s($,"jK","cM",()=>A.dd(""))})();(function nativeSupport(){!function(){var s=function(a){var m={}
m[a]=1
return Object.keys(hunkHelpers.convertToFastObject(m))[0]}
v.getIsolateTag=function(a){return s("___dart_"+a+v.isolateTag)}
var r="___dart_isolate_tags_"
var q=Object[r]||(Object[r]=Object.create(null))
var p="_ZxYxX"
for(var o=0;;o++){var n=s(p+"_"+o+"_")
if(!(n in q)){q[n]=1
v.isolateTag=n
break}}v.dispatchPropertyName=v.getIsolateTag("dispatch_record")}()
hunkHelpers.setOrUpdateInterceptorsByTag({SharedArrayBuffer:A.ap,ArrayBuffer:A.b1,ArrayBufferView:A.bx,DataView:A.bu,Float32Array:A.cj,Float64Array:A.ck,Int16Array:A.cl,Int32Array:A.cm,Int8Array:A.cn,Uint16Array:A.co,Uint32Array:A.cp,Uint8ClampedArray:A.by,CanvasPixelArray:A.by,Uint8Array:A.bz})
hunkHelpers.setOrUpdateLeafTags({SharedArrayBuffer:true,ArrayBuffer:true,ArrayBufferView:false,DataView:true,Float32Array:true,Float64Array:true,Int16Array:true,Int32Array:true,Int8Array:true,Uint16Array:true,Uint32Array:true,Uint8ClampedArray:true,CanvasPixelArray:true,Uint8Array:false})
A.E.$nativeSuperclassTag="ArrayBufferView"
A.bQ.$nativeSuperclassTag="ArrayBufferView"
A.bR.$nativeSuperclassTag="ArrayBufferView"
A.bv.$nativeSuperclassTag="ArrayBufferView"
A.bS.$nativeSuperclassTag="ArrayBufferView"
A.bT.$nativeSuperclassTag="ArrayBufferView"
A.bw.$nativeSuperclassTag="ArrayBufferView"})()
Function.prototype.$1=function(a){return this(a)}
Function.prototype.$2=function(a,b){return this(a,b)}
Function.prototype.$0=function(){return this()}
Function.prototype.$3=function(a,b,c){return this(a,b,c)}
Function.prototype.$4=function(a,b,c,d){return this(a,b,c,d)}
Function.prototype.$5=function(a,b,c,d,e){return this(a,b,c,d,e)}
Function.prototype.$6=function(a,b,c,d,e,f){return this(a,b,c,d,e,f)}
Function.prototype.$1$1=function(a){return this(a)}
convertAllToFastObject(w)
convertToFastObject($);(function(a){if(typeof document==="undefined"){a(null)
return}if(typeof document.currentScript!="undefined"){a(document.currentScript)
return}var s=document.scripts
function onLoad(b){for(var q=0;q<s.length;++q){s[q].removeEventListener("load",onLoad,false)}a(b.target)}for(var r=0;r<s.length;++r){s[r].addEventListener("load",onLoad,false)}})(function(a){v.currentScript=a
var s=A.jA
if(typeof dartMainRunner==="function"){dartMainRunner(s,[])}else{s([])}})})()